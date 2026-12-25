"""Normalização FFmpeg, ASR CPU janelado/reconciliado e ancoragem de silêncio inicial."""

from __future__ import annotations

import difflib
import hashlib
import json
import math
import re
import shutil
import struct
import subprocess
import tempfile
import threading
import unicodedata
import wave
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Protocol

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.models import new_uuid, utc_now_iso
from packages.storage.db import Database

DEFAULT_MAX_DURATION_MS = 180 * 60 * 1000  # 180 minutos (§5.1)
DEFAULT_WINDOW_MS = 600_000  # 10 minutos (§5.2)
DEFAULT_OVERLAP_MS = 15_000  # 15 segundos (§5.2)
DEFAULT_SILENCE_THRESHOLD_RMS = 0.005
DEFAULT_SILENCE_FRAME_MS = 50
DEFAULT_FFMPEG_TIMEOUT_SECONDS = 300
_HEARTBEAT_INTERVAL_SECONDS = 5.0
_DEDUP_SIMILARITY_THRESHOLD = 0.80
_DEDUP_MAX_GAP_MS = 500
_OVERLAP_ZONE_MS = 1500
_OVERLAP_SUBSET_THRESHOLD = 0.60
_OVERLAP_MIN_PREFIX_WORDS = 3
_NON_ALNUM_RE = re.compile(r"[^\w\s]", flags=re.UNICODE)
_MULTI_SPACE_RE = re.compile(r"\s+")
_COMPACT_ALNUM_RE = re.compile(r"[\W_]+", flags=re.UNICODE)


@dataclass(frozen=True, slots=True)
class MediaProbeInfo:
    """Metadados técnicos extraídos via `ffprobe`."""

    duration_ms: int
    codec: str | None
    sample_rate: int | None
    channels: int | None
    has_audio: bool
    start_time_ms: int = 0


@dataclass(frozen=True, slots=True)
class AsrSegment:
    """Segmento transcrito com timestamps em milissegundos."""

    start_ms: int
    end_ms: int
    text: str
    speaker: str | None = None
    word_times: list[dict[str, Any]] | None = None


class AsrBackend(Protocol):
    """Contrato de backend ASR (real local ou determinístico para CI)."""

    model_name: str
    model_version: str

    def transcribe_window(
        self,
        wav_path: Path,
        *,
        language: str = "pt",
        offset_ms: int = 0,
        window_duration_ms: int | None = None,
    ) -> list[AsrSegment]:
        """Transcreve uma janela WAV 16 kHz mono retornando timestamps locais."""


def _require_tool(name: str) -> str:
    resolved = shutil.which(name)
    if not resolved:
        raise DestiladorError(
            ErrorCode.SERVICE_UNAVAILABLE,
            f"Ferramenta obrigatória '{name}' não encontrada no PATH.",
            status_code=503,
            retryable=False,
        )
    return resolved


def _clean_text(text: str) -> str:
    return _MULTI_SPACE_RE.sub(" ", text).strip()


def _normalize_for_compare(text: str) -> str:
    lowered = text.lower()
    stripped = _NON_ALNUM_RE.sub(" ", lowered)
    return _MULTI_SPACE_RE.sub(" ", stripped).strip()


def normalize_whisper_language(language: str | None) -> str | None:
    """Normaliza código BCP-47 para o código ISO-639-1 esperado pelo faster-whisper."""
    if language is None:
        return None
    cleaned = language.strip().replace("_", "-")
    if not cleaned:
        return None
    primary = cleaned.split("-", 1)[0].strip().lower()
    return primary or None


def _tokenize_normalized(text: str) -> list[str]:
    norm = _normalize_for_compare(text)
    return norm.split() if norm else []


def _drop_leading_normalized_words(text: str, drop_count: int) -> str:
    """Remove os primeiros ``drop_count`` tokens normalizados preservando o restante original."""
    if drop_count <= 0:
        return _clean_text(text)
    raw_tokens = text.split()
    removed = 0
    cut_idx = 0
    for idx, raw_tok in enumerate(raw_tokens):
        sub_tokens = _tokenize_normalized(raw_tok)
        if not sub_tokens:
            cut_idx = idx + 1
            continue
        removed += len(sub_tokens)
        cut_idx = idx + 1
        if removed >= drop_count:
            break
    return _clean_text(" ".join(raw_tokens[cut_idx:]))


def _normalize_compact_token(token: str) -> str:
    """Normaliza token removendo acentos, hífens e pontuação (ex.: 'FTS-5' -> 'fts5')."""
    decomposed = unicodedata.normalize("NFKD", token.lower())
    without_accents = "".join(ch for ch in decomposed if not unicodedata.combining(ch))
    return _COMPACT_ALNUM_RE.sub("", without_accents)


def _tokenize_compact(text: str) -> list[str]:
    tokens: list[str] = []
    for raw_tok in text.split():
        norm = _normalize_compact_token(raw_tok)
        if norm:
            tokens.append(norm)
    return tokens


def _drop_leading_raw_words(text: str, drop_count: int) -> str:
    """Remove os primeiros ``drop_count`` tokens compactos preservando o restante original."""
    if drop_count <= 0:
        return _clean_text(text)
    raw_tokens = text.split()
    removed = 0
    cut_idx = 0
    for idx, raw_tok in enumerate(raw_tokens):
        norm = _normalize_compact_token(raw_tok)
        cut_idx = idx + 1
        if not norm:
            continue
        removed += 1
        if removed >= drop_count:
            break
    return _clean_text(" ".join(raw_tokens[cut_idx:]))


def _find_overlap_prefix_drop_count(prev_text: str, curr_text: str) -> int:
    """Encontra prefixo duplicado no início de ``curr_text`` face ao sufixo de ``prev_text``."""
    prev_tokens = _tokenize_compact(prev_text)
    curr_tokens = _tokenize_compact(curr_text)
    if not prev_tokens or not curr_tokens:
        return 0

    max_k = min(len(prev_tokens), len(curr_tokens))
    # 1) N-grama (>= 2 palavras normalizadas consecutivas) do sufixo de prev no início de curr.
    for k in range(max_k, 1, -1):
        if prev_tokens[-k:] == curr_tokens[:k]:
            return k

    # 2) N-grama (>= 2 palavras) precedido por fragmento de palavra partida (ex.: 'FTS-5' -> '5').
    if len(curr_tokens) >= 3:
        for k in range(min(len(prev_tokens), len(curr_tokens) - 1), 1, -1):
            needle = curr_tokens[1 : 1 + k]
            limit = len(prev_tokens) - k
            for pos in range(limit, 0, -1):
                if (
                    prev_tokens[pos : pos + k] == needle
                    and prev_tokens[pos - 1].endswith(curr_tokens[0])
                ):
                    return 1 + k

    # 3) Última palavra truncada/prefixo >= 4 chars (ex.: 'unita' vs 'unitarios').
    last_prev = prev_tokens[-1]
    first_curr = curr_tokens[0]
    if len(last_prev) >= 4 and len(first_curr) >= 4:
        if first_curr.startswith(last_prev) or last_prev.startswith(first_curr):
            return 1

    return 0


def _shift_word_times(
    word_times: list[dict[str, Any]] | None,
    offset_ms: int,
    duration_ms: int,
) -> list[dict[str, Any]] | None:
    if not word_times:
        return None
    shifted: list[dict[str, Any]] = []
    for item in word_times:
        entry = dict(item)
        if "start_ms" in entry and entry["start_ms"] is not None:
            entry["start_ms"] = max(0, min(duration_ms, int(entry["start_ms"]) + offset_ms))
        if "end_ms" in entry and entry["end_ms"] is not None:
            entry["end_ms"] = max(0, min(duration_ms, int(entry["end_ms"]) + offset_ms))
        shifted.append(entry)
    return shifted


def probe_media(
    path: Path,
    *,
    max_duration_ms: int = DEFAULT_MAX_DURATION_MS,
) -> MediaProbeInfo:
    """Inspeciona arquivo de mídia via `ffprobe` e valida presença de áudio e duração máxima."""
    target = Path(path)
    if not target.is_file():
        raise DestiladorError(
            ErrorCode.NOT_FOUND,
            f"Arquivo de mídia não encontrado: {target.name}.",
            status_code=404,
        )

    ffprobe_bin = _require_tool("ffprobe")
    try:
        proc = subprocess.run(
            [
                ffprobe_bin,
                "-v",
                "error",
                "-print_format",
                "json",
                "-show_format",
                "-show_streams",
                str(target),
            ],
            shell=False,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            check=False,
            timeout=DEFAULT_FFMPEG_TIMEOUT_SECONDS,
        )
    except subprocess.TimeoutExpired as exc:
        raise DestiladorError(
            ErrorCode.SERVICE_UNAVAILABLE,
            f"Timeout ao inspecionar mídia com ffprobe após {DEFAULT_FFMPEG_TIMEOUT_SECONDS}s.",
            status_code=504,
            retryable=True,
        ) from exc
    if proc.returncode != 0:
        raise DestiladorError(
            ErrorCode.SOURCE_UNSUPPORTED,
            (
                "Falha ao inspecionar mídia com ffprobe: "
                f"{proc.stderr.strip() or 'erro desconhecido'}."
            ),
            status_code=422,
        )

    try:
        payload = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        raise DestiladorError(
            ErrorCode.SOURCE_UNSUPPORTED,
            "Saída JSON inválida do ffprobe.",
            status_code=422,
        ) from exc

    streams = payload.get("streams") or []
    audio_stream = next(
        (s for s in streams if isinstance(s, dict) and s.get("codec_type") == "audio"),
        None,
    )
    has_audio = audio_stream is not None

    raw_duration: Any = (payload.get("format") or {}).get("duration")
    if raw_duration is None and audio_stream is not None:
        raw_duration = audio_stream.get("duration")

    duration_ms = 0
    if raw_duration is not None:
        try:
            duration_ms = int(round(float(raw_duration) * 1000.0))
        except (TypeError, ValueError):
            duration_ms = 0

    if not has_audio:
        raise DestiladorError(
            ErrorCode.SOURCE_UNSUPPORTED,
            "O arquivo de mídia não contém trilha de áudio válida.",
            status_code=422,
        )
    if duration_ms <= 0:
        raise DestiladorError(
            ErrorCode.SOURCE_UNSUPPORTED,
            "Não foi possível determinar uma duração válida para a mídia.",
            status_code=422,
        )
    if duration_ms > max_duration_ms:
        raise DestiladorError(
            ErrorCode.PAYLOAD_TOO_LARGE,
            (
                f"Duração da mídia ({duration_ms} ms) excede o limite máximo "
                f"de {max_duration_ms} ms."
            ),
            status_code=413,
        )

    codec = audio_stream.get("codec_name") if audio_stream else None
    sample_rate_raw = audio_stream.get("sample_rate") if audio_stream else None
    channels_raw = audio_stream.get("channels") if audio_stream else None
    raw_start_time = audio_stream.get("start_time") if audio_stream else None
    if raw_start_time is None:
        raw_start_time = (payload.get("format") or {}).get("start_time")

    start_time_ms = 0
    if raw_start_time is not None:
        try:
            parsed_start = float(raw_start_time)
            if math.isfinite(parsed_start) and parsed_start > 0:
                start_time_ms = int(round(parsed_start * 1000.0))
        except (TypeError, ValueError):
            start_time_ms = 0

    sample_rate = int(sample_rate_raw) if sample_rate_raw is not None else None
    channels = int(channels_raw) if channels_raw is not None else None

    return MediaProbeInfo(
        duration_ms=duration_ms,
        codec=str(codec) if codec is not None else None,
        sample_rate=sample_rate,
        channels=channels,
        has_audio=has_audio,
        start_time_ms=start_time_ms,
    )


def normalize_audio_16k_mono(input_path: Path, output_wav: Path) -> Path:
    """Normaliza mídia para WAV PCM s16le 16 kHz mono preservando integralmente o relógio."""
    src = Path(input_path)
    dst = Path(output_wav)
    if not src.is_file():
        raise DestiladorError(
            ErrorCode.NOT_FOUND,
            f"Arquivo de entrada não encontrado: {src.name}.",
            status_code=404,
        )

    dst.parent.mkdir(parents=True, exist_ok=True)
    ffmpeg_bin = _require_tool("ffmpeg")
    try:
        proc = subprocess.run(
            [
                ffmpeg_bin,
                "-y",
                "-v",
                "error",
                "-i",
                str(src),
                "-vn",
                "-ac",
                "1",
                "-ar",
                "16000",
                "-c:a",
                "pcm_s16le",
                str(dst),
            ],
            shell=False,
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
            check=False,
            timeout=DEFAULT_FFMPEG_TIMEOUT_SECONDS,
        )
    except subprocess.TimeoutExpired as exc:
        raise DestiladorError(
            ErrorCode.SERVICE_UNAVAILABLE,
            f"Timeout ao normalizar áudio com ffmpeg após {DEFAULT_FFMPEG_TIMEOUT_SECONDS}s.",
            status_code=504,
            retryable=True,
        ) from exc
    if proc.returncode != 0 or not dst.is_file():
        raise DestiladorError(
            ErrorCode.SOURCE_UNSUPPORTED,
            f"Falha ao normalizar áudio com ffmpeg: {proc.stderr.strip() or 'erro desconhecido'}.",
            status_code=422,
        )
    return dst


def detect_leading_silence_ms(
    wav_path: Path,
    threshold_rms: float = DEFAULT_SILENCE_THRESHOLD_RMS,
    frame_ms: int = DEFAULT_SILENCE_FRAME_MS,
) -> int:
    """Mede silêncio inicial em WAV PCM s16le por energia RMS sem modificar o arquivo."""
    path = Path(wav_path)
    if not path.is_file():
        raise DestiladorError(
            ErrorCode.NOT_FOUND,
            f"Arquivo WAV não encontrado: {path.name}.",
            status_code=404,
        )
    if frame_ms <= 0:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "frame_ms deve ser maior que zero.",
            status_code=422,
        )

    with wave.open(str(path), "rb") as wf:
        channels = wf.getnchannels()
        sampwidth = wf.getsampwidth()
        sample_rate = wf.getframerate()
        total_frames = wf.getnframes()

        if sampwidth != 2:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                f"Apenas WAV PCM 16-bit é suportado (sampwidth={sampwidth}).",
                status_code=422,
            )
        if sample_rate <= 0 or total_frames == 0:
            return 0

        chunk_frames = max(1, int(round(sample_rate * frame_ms / 1000.0)))
        processed_frames = 0

        while processed_frames < total_frames:
            raw = wf.readframes(chunk_frames)
            if not raw:
                break
            sample_count = len(raw) // 2
            if sample_count == 0:
                break
            samples = struct.unpack(f"<{sample_count}h", raw[: sample_count * 2])
            mean_sq = sum((s / 32768.0) ** 2 for s in samples) / sample_count
            rms = math.sqrt(mean_sq)
            if rms >= threshold_rms:
                return int(round(processed_frames * 1000.0 / sample_rate))
            processed_frames += sample_count // max(1, channels)

        return int(round(total_frames * 1000.0 / sample_rate))


def extract_wav_window(
    wav_path: Path,
    output_wav: Path,
    start_ms: int,
    end_ms: int,
) -> Path:
    """Extrai uma fatia exata de um WAV PCM sem recodificação ou drift."""
    src = Path(wav_path)
    dst = Path(output_wav)
    dst.parent.mkdir(parents=True, exist_ok=True)

    with wave.open(str(src), "rb") as wf_in:
        sample_rate = wf_in.getframerate()
        total_frames = wf_in.getnframes()
        start_frame = max(0, min(total_frames, int(round(start_ms * sample_rate / 1000.0))))
        end_frame = max(start_frame, min(total_frames, int(round(end_ms * sample_rate / 1000.0))))
        wf_in.setpos(start_frame)
        frames = wf_in.readframes(end_frame - start_frame)

        with wave.open(str(dst), "wb") as wf_out:
            wf_out.setnchannels(wf_in.getnchannels())
            wf_out.setsampwidth(wf_in.getsampwidth())
            wf_out.setframerate(sample_rate)
            wf_out.writeframes(frames)

    return dst


def compute_windows(
    duration_ms: int,
    window_ms: int = DEFAULT_WINDOW_MS,
    overlap_ms: int = DEFAULT_OVERLAP_MS,
) -> list[tuple[int, int]]:
    """Calcula janelas `(start_ms, end_ms)` com sobreposição para mídias longas (§5.2)."""
    if duration_ms <= 0:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "duration_ms deve ser maior que zero.",
            status_code=422,
        )
    if window_ms <= 0:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "window_ms deve ser maior que zero.",
            status_code=422,
        )
    if overlap_ms < 0 or overlap_ms >= window_ms:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "overlap_ms deve ser >= 0 e menor que window_ms.",
            status_code=422,
        )

    if duration_ms <= window_ms:
        return [(0, duration_ms)]

    step = window_ms - overlap_ms
    windows: list[tuple[int, int]] = []
    start = 0
    while start < duration_ms:
        end = min(start + window_ms, duration_ms)
        windows.append((start, end))
        if end >= duration_ms:
            break
        start += step
    return windows


def _is_duplicate_segment(
    prev: AsrSegment,
    prev_win_idx: int,
    curr: AsrSegment,
    curr_win_idx: int,
    *,
    prev_win_end_ms: int | None = None,
    prev_orig_range: tuple[int, int] | None = None,
    curr_orig_range: tuple[int, int] | None = None,
) -> bool:
    if prev_win_idx == curr_win_idx:
        return False
    if prev_win_end_ms is not None and curr.start_ms >= prev_win_end_ms:
        return False

    p_start, p_end = (
        prev_orig_range if prev_orig_range is not None else (prev.start_ms, prev.end_ms)
    )
    c_start, c_end = (
        curr_orig_range if curr_orig_range is not None else (curr.start_ms, curr.end_ms)
    )
    overlap_ms = min(p_end, c_end) - max(p_start, c_start)
    shorter_ms = min(p_end - p_start, c_end - c_start)
    if shorter_ms <= 0 or overlap_ms < 0.5 * shorter_ms:
        return False

    norm_prev = _normalize_for_compare(prev.text)
    norm_curr = _normalize_for_compare(curr.text)
    if not norm_prev or not norm_curr:
        return False
    if norm_prev == norm_curr:
        return True

    ratio = difflib.SequenceMatcher(None, norm_prev, norm_curr).ratio()
    return ratio >= _DEDUP_SIMILARITY_THRESHOLD


def reconcile_window_segments(
    window_results: list[tuple[int, list[AsrSegment]]],
    duration_ms: int,
    window_bounds: list[tuple[int, int]] | None = None,
) -> list[AsrSegment]:
    """Soma offsets de janela, deduplica fronteiras e garante invariantes temporais."""
    if duration_ms <= 0:
        return []

    sorted_windows = sorted(window_results, key=lambda item: item[0])
    bounds_by_start: dict[int, tuple[int, int]] = (
        {int(s): (int(s), int(e)) for s, e in window_bounds}
        if window_bounds
        else {}
    )

    per_window: list[tuple[int, int | None, list[AsrSegment]]] = []
    for win_idx, (offset_ms, segs) in enumerate(sorted_windows):
        off = int(offset_ms)
        bound = bounds_by_start.get(off)
        if bound is None and window_bounds and win_idx < len(window_bounds):
            bound = (int(window_bounds[win_idx][0]), int(window_bounds[win_idx][1]))
        win_start = bound[0] if bound is not None else off
        win_end = bound[1] if bound is not None else None

        shifted: list[AsrSegment] = []
        for seg in segs:
            text = _clean_text(seg.text)
            if not text:
                continue
            start_ms = max(0, int(seg.start_ms) + off)
            end_ms = min(duration_ms, int(seg.end_ms) + off)
            if start_ms >= duration_ms or end_ms <= start_ms:
                continue
            shifted.append(
                AsrSegment(
                    start_ms=start_ms,
                    end_ms=end_ms,
                    text=text,
                    speaker=seg.speaker,
                    word_times=_shift_word_times(seg.word_times, off, duration_ms),
                )
            )
        shifted.sort(key=lambda s: (s.start_ms, s.end_ms))
        per_window.append((win_start, win_end, shifted))

    # Reconciliação sem buracos entre janelas consecutivas com sobreposição:
    # na janela i mantemos todo segmento com start_ms < mid_ms; na janela i+1 usamos
    # last_kept_end_ms como fronteira real de cobertura.
    filtered_windows: list[tuple[int, int | None, list[AsrSegment]]] = []
    for idx, (win_start, win_end, segs) in enumerate(per_window):
        kept = list(segs)
        if idx + 1 < len(per_window) and win_end is not None:
            next_start, _next_end, _next_segs = per_window[idx + 1]
            if next_start < win_end:
                mid_next = (next_start + win_end) // 2
                kept = [seg for seg in kept if seg.start_ms < mid_next]
        filtered_windows.append((win_start, win_end, kept))

    # Reconciliação de fronteira baseada em last_kept_end_ms e deduplicação estrita no overlap.
    reconciled: list[tuple[int, tuple[int, int], AsrSegment]] = []
    for win_idx, (_win_start, _win_end, segs) in enumerate(filtered_windows):
        prev_win_end = filtered_windows[win_idx - 1][1] if win_idx > 0 else None
        last_prev_seg: AsrSegment | None = None
        last_kept_end_ms: int | None = None
        if win_idx > 0 and reconciled:
            last_prev_seg = max(
                (s for _, _, s in reconciled),
                key=lambda s: (s.end_ms, s.start_ms),
            )
            last_kept_end_ms = last_prev_seg.end_ms

        for seg in segs:
            orig_range = (seg.start_ms, seg.end_ms)
            # Qualquer deduplicação entre janelas (temporal ou textual) só pode atuar
            # quando o segmento começa antes de prev_win_end (quando conhecido).
            in_prev_window = prev_win_end is None or seg.start_ms < prev_win_end
            if in_prev_window and last_kept_end_ms is not None and last_prev_seg is not None:
                if seg.end_ms <= last_kept_end_ms:
                    continue
                if seg.start_ms < last_kept_end_ms < seg.end_ms:
                    drop_count = _find_overlap_prefix_drop_count(
                        last_prev_seg.text, seg.text
                    )
                    if drop_count > 0:
                        orig_overlap_ms = min(
                            last_prev_seg.end_ms, orig_range[1]
                        ) - max(last_prev_seg.start_ms, orig_range[0])
                        shorter_ms = min(
                            last_prev_seg.end_ms - last_prev_seg.start_ms,
                            orig_range[1] - orig_range[0],
                        )
                        min_ratio = 0.5 if drop_count > 1 else 0.25
                        if shorter_ms <= 0 or orig_overlap_ms < min_ratio * shorter_ms:
                            drop_count = 0
                    if drop_count > 0:
                        trimmed_text = _drop_leading_raw_words(seg.text, drop_count)
                        if not trimmed_text:
                            continue
                        new_word_times = (
                            seg.word_times[drop_count:] if seg.word_times else None
                        )
                    else:
                        trimmed_text = seg.text
                        new_word_times = seg.word_times
                    new_start_ms = last_kept_end_ms
                    if new_start_ms >= seg.end_ms:
                        continue
                    seg = AsrSegment(
                        start_ms=new_start_ms,
                        end_ms=seg.end_ms,
                        text=trimmed_text,
                        speaker=seg.speaker,
                        word_times=new_word_times,
                    )

            duplicate_idx: int | None = None
            if prev_win_end is None or orig_range[0] < prev_win_end:
                for back in range(len(reconciled) - 1, max(-1, len(reconciled) - 6), -1):
                    prev_win_idx, prev_orig_range, prev_seg = reconciled[back]
                    prev_seg_win_end = filtered_windows[prev_win_idx][1]
                    if _is_duplicate_segment(
                        prev_seg,
                        prev_win_idx,
                        seg,
                        win_idx,
                        prev_win_end_ms=prev_seg_win_end,
                        prev_orig_range=prev_orig_range,
                        curr_orig_range=orig_range,
                    ):
                        duplicate_idx = back
                        break

            if duplicate_idx is not None:
                prev_win_idx, prev_orig_range, prev_seg = reconciled[duplicate_idx]
                prev_dur = prev_seg.end_ms - prev_seg.start_ms
                curr_dur = seg.end_ms - seg.start_ms
                if len(seg.text) > len(prev_seg.text) or (
                    len(seg.text) == len(prev_seg.text) and curr_dur > prev_dur
                ):
                    reconciled[duplicate_idx] = (prev_win_idx, prev_orig_range, seg)
                continue

            reconciled.append((win_idx, orig_range, seg))

    # Garante ordenação estritamente monotônica por start_ms e limites válidos
    final: list[AsrSegment] = []
    for _, _, seg in reconciled:
        start_ms = max(0, seg.start_ms)
        end_ms = min(duration_ms, seg.end_ms)
        if final and start_ms <= final[-1].start_ms:
            next_start = final[-1].start_ms + 1
            if next_start >= end_ms:
                continue
            start_ms = next_start
        if end_ms <= start_ms or end_ms > duration_ms:
            continue
        final.append(
            AsrSegment(
                start_ms=start_ms,
                end_ms=end_ms,
                text=seg.text,
                speaker=seg.speaker,
                word_times=seg.word_times,
            )
        )
    return final


class MockAsrBackend:
    """Backend ASR determinístico para CI sem rede nem download de modelo."""

    def __init__(
        self,
        *,
        segments_by_offset: dict[int, list[AsrSegment]] | None = None,
        default_segments: list[AsrSegment] | None = None,
        fail_on_offset: int | None = None,
        model_name: str = "mock-asr",
        model_version: str = "1.0",
    ) -> None:
        self.model_name = model_name
        self.model_version = model_version
        self._segments_by_offset = dict(segments_by_offset or {})
        self._default_segments = list(default_segments or [])
        self._fail_on_offset = fail_on_offset
        self.calls: list[dict[str, Any]] = []

    def transcribe_window(
        self,
        wav_path: Path,
        *,
        language: str = "pt",
        offset_ms: int = 0,
        window_duration_ms: int | None = None,
    ) -> list[AsrSegment]:
        self.calls.append(
            {
                "wav_path": str(wav_path),
                "language": language,
                "offset_ms": offset_ms,
                "window_duration_ms": window_duration_ms,
            }
        )
        if self._fail_on_offset is not None and offset_ms == self._fail_on_offset:
            raise RuntimeError(f"Falha simulada no ASR para offset_ms={offset_ms}")
        if offset_ms in self._segments_by_offset:
            return list(self._segments_by_offset[offset_ms])
        return list(self._default_segments)


class FasterWhisperBackend:
    """Backend real CPU via `faster-whisper`, carregando WAV via stdlib `wave` + `numpy`."""

    def __init__(
        self,
        *,
        model_size: str = "small",
        device: str = "cpu",
        compute_type: str = "int8",
        cpu_threads: int = 4,
        num_workers: int = 1,
        vad_filter: bool = False,
    ) -> None:
        self.model_name = f"faster-whisper-{model_size}"
        self.model_version = model_size
        self.model_size = model_size
        self.device = device
        self.compute_type = compute_type
        self.cpu_threads = cpu_threads
        self.num_workers = num_workers
        self.vad_filter = vad_filter
        self._model: Any = None

    def _ensure_model(self) -> Any:
        if self._model is not None:
            return self._model
        try:
            from faster_whisper import WhisperModel
        except ImportError as exc:
            raise DestiladorError(
                ErrorCode.SERVICE_UNAVAILABLE,
                "Dependência opcional 'faster-whisper' não instalada neste ambiente.",
                status_code=503,
            ) from exc

        # Achado F0 #1: fixar cpu_threads=4, num_workers=1 para evitar travamento em CPU híbrido.
        self._model = WhisperModel(
            self.model_size,
            device=self.device,
            compute_type=self.compute_type,
            cpu_threads=self.cpu_threads,
            num_workers=self.num_workers,
        )
        return self._model

    @staticmethod
    def _load_wav_float32(wav_path: Path) -> Any:
        """Carrega WAV PCM s16le 16 kHz mono sem PyAV (achado F0 #2)."""
        try:
            import numpy as np
        except ImportError as exc:
            raise DestiladorError(
                ErrorCode.SERVICE_UNAVAILABLE,
                "Dependência opcional 'numpy' não instalada neste ambiente.",
                status_code=503,
            ) from exc

        with wave.open(str(wav_path), "rb") as wf:
            if wf.getsampwidth() != 2:
                raise DestiladorError(
                    ErrorCode.VALIDATION_ERROR,
                    "WAV para ASR deve ser PCM 16-bit (s16le).",
                    status_code=422,
                )
            raw = wf.readframes(wf.getnframes())
        return np.frombuffer(raw, dtype=np.int16).astype(np.float32) / 32768.0

    def transcribe_window(
        self,
        wav_path: Path,
        *,
        language: str = "pt",
        offset_ms: int = 0,
        window_duration_ms: int | None = None,
    ) -> list[AsrSegment]:
        del offset_ms, window_duration_ms
        model = self._ensure_model()
        audio = self._load_wav_float32(wav_path)
        normalized_language = normalize_whisper_language(language)
        raw_segments, _info = model.transcribe(
            audio,
            language=normalized_language,
            vad_filter=self.vad_filter,
        )
        segments: list[AsrSegment] = []
        for seg in raw_segments:
            text = _clean_text(str(getattr(seg, "text", "")))
            if not text:
                continue
            start_ms = max(0, int(round(float(seg.start) * 1000.0)))
            end_ms = max(start_ms + 1, int(round(float(seg.end) * 1000.0)))
            segments.append(AsrSegment(start_ms=start_ms, end_ms=end_ms, text=text))
        return segments


def _get_existing_transcript(db: Database, source_id: str) -> dict[str, Any] | None:
    with db.connect() as conn:
        row = conn.execute(
            """
            SELECT id, source_id, method, model_name, model_version, language,
                   content_hash, duration_ms, quality_flags_json, created_at
            FROM transcripts
            WHERE source_id = ?
            ORDER BY created_at DESC
            LIMIT 1
            """,
            (source_id,),
        ).fetchone()
        if row is None:
            return None
        seg_count_row = conn.execute(
            "SELECT COUNT(*) AS cnt FROM segments WHERE transcript_id = ?",
            (row["id"],),
        ).fetchone()
        seg_count = int(seg_count_row["cnt"]) if seg_count_row else 0
        if seg_count <= 0:
            return None
        return {
            **dict(row),
            "transcript_id": row["id"],
            "segment_count": seg_count,
            "reused": True,
        }


def _anchor_first_segment_to_silence(
    segs: list[AsrSegment],
    leading_silence_ms: int,
) -> list[AsrSegment]:
    """Ajusta `start_ms` do 1º segmento quando o ASR ignora silêncio inicial (achado F0 #3)."""
    if not segs or leading_silence_ms <= 0:
        return segs
    first = segs[0]
    if first.start_ms < leading_silence_ms - 500 and leading_silence_ms < first.end_ms:
        adjusted = AsrSegment(
            start_ms=leading_silence_ms,
            end_ms=first.end_ms,
            text=first.text,
            speaker=first.speaker,
            word_times=first.word_times,
        )
        return [adjusted, *segs[1:]]
    return segs


def transcribe_media_windowed(
    db: Database,
    source_id: str,
    audio_path: Path,
    backend: AsrBackend,
    language: str = "pt",
    window_ms: int = DEFAULT_WINDOW_MS,
    overlap_ms: int = DEFAULT_OVERLAP_MS,
    on_window_done: Callable[[int, int, list[AsrSegment]], None] | None = None,
    start_window_index: int = 0,
    *,
    prior_window_results: list[tuple[int, list[AsrSegment]]] | None = None,
    reuse_existing: bool = True,
    work_dir: Path | None = None,
    leading_silence_threshold_rms: float = DEFAULT_SILENCE_THRESHOLD_RMS,
    heartbeat_cb: Callable[[], bool] | None = None,
    is_canceled_cb: Callable[[], bool] | None = None,
) -> dict[str, Any]:
    """Executa normalização FFmpeg, ASR janelado com retomada e persistência atômica no SQLite."""
    if reuse_existing:
        existing = _get_existing_transcript(db, source_id)
        if existing is not None:
            return existing

    probe = probe_media(audio_path)
    duration_ms = probe.duration_ms
    windows = compute_windows(duration_ms, window_ms=window_ms, overlap_ms=overlap_ms)

    lease_lost = threading.Event()

    def _run_in_dir(
        base_dir: Path,
    ) -> tuple[list[tuple[int, list[AsrSegment]]], int, int | None]:
        normalized_wav = base_dir / "normalized_16k_mono.wav"
        normalize_audio_16k_mono(audio_path, normalized_wav)
        leading_silence_ms = detect_leading_silence_ms(
            normalized_wav,
            threshold_rms=leading_silence_threshold_rms,
        )

        window_results: list[tuple[int, list[AsrSegment]]] = list(prior_window_results or [])

        for idx, (win_start, win_end) in enumerate(windows):
            if idx < start_window_index:
                continue
            if is_canceled_cb is not None and is_canceled_cb():
                return window_results, leading_silence_ms, idx
            if lease_lost.is_set():
                return window_results, leading_silence_ms, idx
            if heartbeat_cb is not None and heartbeat_cb() is False:
                lease_lost.set()
                return window_results, leading_silence_ms, idx

            win_wav = base_dir / f"window_{idx:04d}.wav"
            extract_wav_window(normalized_wav, win_wav, win_start, win_end)

            stop_hb = threading.Event()
            hb_thread: threading.Thread | None = None
            if heartbeat_cb is not None:

                def _hb_loop(event: threading.Event = stop_hb) -> None:
                    while not event.wait(_HEARTBEAT_INTERVAL_SECONDS):
                        if heartbeat_cb() is False:
                            lease_lost.set()
                            return

                hb_thread = threading.Thread(target=_hb_loop, daemon=True)
                hb_thread.start()

            try:
                segs = backend.transcribe_window(
                    win_wav,
                    language=language,
                    offset_ms=win_start,
                    window_duration_ms=win_end - win_start,
                )
            finally:
                stop_hb.set()
                if hb_thread is not None:
                    hb_thread.join(timeout=1.0)

            if is_canceled_cb is not None and is_canceled_cb():
                return window_results, leading_silence_ms, idx
            if lease_lost.is_set():
                return window_results, leading_silence_ms, idx
            if heartbeat_cb is not None and heartbeat_cb() is False:
                lease_lost.set()
                return window_results, leading_silence_ms, idx

            if idx == 0 and leading_silence_ms > 0:
                segs = _anchor_first_segment_to_silence(segs, leading_silence_ms)
            window_results.append((win_start, segs))
            if on_window_done is not None:
                on_window_done(idx, win_start, segs)

        return window_results, leading_silence_ms, None

    if work_dir is not None:
        Path(work_dir).mkdir(parents=True, exist_ok=True)
        window_results, leading_silence_ms, canceled_at = _run_in_dir(Path(work_dir))
    else:
        with tempfile.TemporaryDirectory(prefix="destilador_asr_") as tmp:
            window_results, leading_silence_ms, canceled_at = _run_in_dir(Path(tmp))

    if canceled_at is not None:
        if lease_lost.is_set():
            return {
                "canceled": True,
                "lease_lost": True,
                "windows_completed": canceled_at,
            }
        return {
            "canceled": True,
            "windows_completed": canceled_at,
        }

    reconciled = reconcile_window_segments(
        window_results,
        duration_ms=duration_ms,
        window_bounds=windows,
    )
    # Ignora atraso de priming de codec (ex.: ~69 ms em MP3 Lavf); preserva offsets reais >= 100 ms.
    if probe.start_time_ms >= 100:
        stream_offset_ms = probe.start_time_ms
        max_end_ms = max(
            (seg.end_ms + stream_offset_ms for seg in reconciled),
            default=duration_ms,
        )
        effective_duration_ms = max(duration_ms, max_end_ms)
        reconciled = [
            AsrSegment(
                start_ms=seg.start_ms + stream_offset_ms,
                end_ms=seg.end_ms + stream_offset_ms,
                text=seg.text,
                speaker=seg.speaker,
                word_times=_shift_word_times(
                    seg.word_times,
                    stream_offset_ms,
                    effective_duration_ms,
                ),
            )
            for seg in reconciled
        ]
        duration_ms = effective_duration_ms
    if not reconciled:
        raise DestiladorError(
            ErrorCode.VALIDATION_ERROR,
            "A transcrição ASR não produziu segmentos válidos.",
            status_code=422,
        )

    canonical_payload = [
        {
            "ordinal": idx,
            "start_ms": seg.start_ms,
            "end_ms": seg.end_ms,
            "text": seg.text,
            "speaker": seg.speaker,
        }
        for idx, seg in enumerate(reconciled)
    ]
    content_hash = hashlib.sha256(
        json.dumps(canonical_payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    ).hexdigest()

    transcript_id = new_uuid()
    created_at = utc_now_iso()
    quality_flags = {
        "leading_silence_ms": leading_silence_ms,
        "window_count": len(windows),
        "resumed_from_window": start_window_index,
        "asr_skipped": False,
    }
    quality_flags_json = json.dumps(quality_flags, ensure_ascii=False)

    persisted_segments: list[dict[str, Any]] = []
    with db.connect() as conn:
        conn.execute(
            """
            INSERT INTO transcripts (
                id, source_id, method, model_name, model_version,
                language, content_hash, duration_ms, quality_flags_json, created_at
            )
            VALUES (?, ?, 'asr', ?, ?, ?, ?, ?, ?, ?)
            """,
            (
                transcript_id,
                source_id,
                backend.model_name,
                backend.model_version,
                language,
                content_hash,
                duration_ms,
                quality_flags_json,
                created_at,
            ),
        )
        src_row = conn.execute(
            "SELECT deleted_at FROM sources WHERE id = ?",
            (source_id,),
        ).fetchone()
        source_is_deleted = src_row is None or src_row["deleted_at"] is not None
        for ordinal, seg in enumerate(reconciled):
            seg_id = new_uuid()
            word_times_json = (
                json.dumps(seg.word_times, ensure_ascii=False)
                if seg.word_times is not None
                else None
            )
            conn.execute(
                """
                INSERT INTO segments (
                    id, transcript_id, ordinal, start_ms, end_ms, text, speaker, word_times_json
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    seg_id,
                    transcript_id,
                    ordinal,
                    seg.start_ms,
                    seg.end_ms,
                    seg.text,
                    seg.speaker,
                    word_times_json,
                ),
            )
            if not source_is_deleted:
                conn.execute(
                    """
                    INSERT INTO search_fts (entity_type, entity_id, source_id, title, body)
                    VALUES ('segment', ?, ?, '', ?)
                    """,
                    (seg_id, source_id, seg.text),
                )
            persisted_segments.append(
                {
                    "id": seg_id,
                    "transcript_id": transcript_id,
                    "ordinal": ordinal,
                    "start_ms": seg.start_ms,
                    "end_ms": seg.end_ms,
                    "text": seg.text,
                    "speaker": seg.speaker,
                    "word_times_json": word_times_json,
                }
            )
        conn.execute(
            """
            UPDATE sources
            SET duration_ms = COALESCE(duration_ms, ?)
            WHERE id = ?
            """,
            (duration_ms, source_id),
        )

    return {
        "id": transcript_id,
        "transcript_id": transcript_id,
        "source_id": source_id,
        "method": "asr",
        "model_name": backend.model_name,
        "model_version": backend.model_version,
        "language": language,
        "content_hash": content_hash,
        "duration_ms": duration_ms,
        "segment_count": len(persisted_segments),
        "window_count": len(windows),
        "leading_silence_ms": leading_silence_ms,
        "reused": False,
        "segments": persisted_segments,
        "created_at": created_at,
    }
