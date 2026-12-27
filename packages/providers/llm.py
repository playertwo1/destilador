"""Adaptadores LLM (Mock, Ollama local e Remoto opt-in) e BudgetGuard."""

from __future__ import annotations

import json
import re
from dataclasses import dataclass, field
from typing import Any, Protocol
from urllib.parse import urlsplit

import httpx
from pydantic import BaseModel, ConfigDict

from packages.domain.errors import DestiladorError, ErrorCode
from packages.domain.lenses import (
    ExtractedInsightDraft,
    InsightKind,
    LensExtractionOutput,
    SupportKind,
)

DEFAULT_OLLAMA_BASE_URL = "http://127.0.0.1:11434"
DEFAULT_OLLAMA_MODEL = "llama3.1:8b"
DEFAULT_REMOTE_MAX_COST_USD = 1.0
FABRICATED_SEGMENT_ID = "00000000-0000-4000-8000-00000000dead"

_LOOPBACK_HOSTNAMES = frozenset({"127.0.0.1", "localhost", "::1"})

_SEGMENT_ID_RE = re.compile(r"\[segment_id=([^\]]+)\]")
_LENS_KEY_RE = re.compile(r"^lens_key:\s*([a-zA-Z0-9_-]+)\s*$", re.MULTILINE)


class LlmResponse(BaseModel):
    """Resposta bruta padronizada de um adaptador LLM."""

    model_config = ConfigDict(extra="forbid")

    raw_text: str
    tokens_in: int
    tokens_out: int
    cost_estimate: float = 0.0
    provider: str
    model: str


@dataclass
class BudgetGuard:
    """Guarda de orçamento remoto para abortar chamadas ao exceder o teto (AC-23)."""

    max_cost_usd: float
    spent_usd: float = 0.0
    _reserved_usd: float = field(default=0.0, init=False, repr=False)

    def check_and_reserve(self, estimated_cost: float) -> None:
        """Verifica se há saldo e reserva `estimated_cost` antes da chamada remota."""
        if estimated_cost < 0:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Custo estimado não pode ser negativo.",
                status_code=400,
            )
        if self.spent_usd + self._reserved_usd + estimated_cost > self.max_cost_usd + 1e-12:
            raise DestiladorError(
                ErrorCode.RATE_LIMITED,
                "Orçamento remoto excedido.",
                status_code=429,
                retryable=False,
            )
        self._reserved_usd += estimated_cost

    def release(self, estimated_cost: float) -> None:
        """Libera reserva quando a chamada falha antes de consumir créditos."""
        self._reserved_usd = max(0.0, self._reserved_usd - max(0.0, estimated_cost))

    def record_spend(self, actual_cost: float, reserved_cost: float | None = None) -> None:
        """Converte reserva em gasto efetivo acumulado."""
        if actual_cost < 0:
            raise DestiladorError(
                ErrorCode.VALIDATION_ERROR,
                "Custo efetivo não pode ser negativo.",
                status_code=400,
            )
        if reserved_cost is None:
            self._reserved_usd = 0.0
        else:
            self._reserved_usd = max(0.0, self._reserved_usd - max(0.0, reserved_cost))
        self.spent_usd += actual_cost


class LlmAdapter(Protocol):
    """Interface única para adaptadores LLM locais, mock ou remotos."""

    provider_name: str
    model_name: str

    def generate_json(
        self,
        system_prompt: str,
        user_prompt: str,
        schema: dict[str, Any] | None = None,
    ) -> LlmResponse:
        """Executa geração JSON estruturada sem tool calling."""
        ...


def _extract_lens_key(system_prompt: str, user_prompt: str) -> str:
    match = _LENS_KEY_RE.search(user_prompt)
    if match:
        return match.group(1).strip()
    fallback = re.search(r"Lente ativa:\s*([a-zA-Z0-9_-]+)", system_prompt)
    if fallback:
        return fallback.group(1).strip()
    return "technical"


def _build_mock_output(lens_key: str, segment_ids: list[str]) -> LensExtractionOutput:
    if not segment_ids:
        return LensExtractionOutput(lens_key=lens_key, insufficient_evidence=True, items=[])

    first = segment_ids[0]
    second = segment_ids[1] if len(segment_ids) > 1 else first

    if lens_key == "technical":
        items = [
            ExtractedInsightDraft(
                title="Validar schema antes de executar",
                claim="Validar argumentos e entradas contra schema estrito.",
                kind=InsightKind.TECHNIQUE,
                support_kind=SupportKind.DIRECT,
                relevance=3,
                evidence_ids=[first],
            ),
            ExtractedInsightDraft(
                title="Ferramenta de verificação estrutural",
                claim="Uso de validação tipada citada no segmento.",
                kind=InsightKind.TOOL,
                support_kind=SupportKind.SYNTHESIS,
                relevance=2,
                evidence_ids=[second],
            ),
        ]
    elif lens_key == "practical":
        items = [
            ExtractedInsightDraft(
                title="Passo 1: conferir pré-requisitos",
                claim="Verificar os pré-requisitos operacionais antes de iniciar.",
                kind=InsightKind.PREREQUISITE,
                support_kind=SupportKind.DIRECT,
                relevance=3,
                evidence_ids=[first],
                action_json={"step": 1, "origin": "source"},
            ),
            ExtractedInsightDraft(
                title="Cautela antes de aplicar mudanças",
                claim="Confirmar impacto antes de alterar o ambiente.",
                kind=InsightKind.CAUTION,
                support_kind=SupportKind.INFERENCE,
                relevance=2,
                evidence_ids=[second],
                action_json={"step": 2, "origin": "inferred"},
            ),
        ]
    elif lens_key == "knowledge":
        items = [
            ExtractedInsightDraft(
                title="Conceito central apresentado",
                claim="Resumo conceitual derivado estritamente do trecho citado.",
                kind=InsightKind.CONCEPT,
                support_kind=SupportKind.DIRECT,
                relevance=2,
                evidence_ids=[first],
            ),
        ]
    elif lens_key == "critical":
        items = [
            ExtractedInsightDraft(
                title="Tese identificada no conteúdo",
                claim="Posição principal sustentada pelos segmentos fornecidos.",
                kind=InsightKind.THESIS,
                support_kind=SupportKind.SYNTHESIS,
                relevance=3,
                evidence_ids=[first],
            ),
            ExtractedInsightDraft(
                title="Ressalva sobre ausência de contraponto",
                claim="Argumento contrário não aparece nos trechos fornecidos.",
                kind=InsightKind.CAVEAT,
                support_kind=SupportKind.DIRECT,
                relevance=2,
                evidence_ids=[second],
            ),
        ]
    elif lens_key == "opportunity":
        items = [
            ExtractedInsightDraft(
                title="Lacuna observável para aprofundamento",
                claim="Hipótese inferida de melhoria; não atribuída ao autor.",
                kind=InsightKind.GAP,
                support_kind=SupportKind.INFERENCE,
                relevance=2,
                evidence_ids=[first],
            ),
        ]
    else:
        items = [
            ExtractedInsightDraft(
                title="Item extraído por lente personalizada",
                claim="Observação aderente às instruções validadas da lente.",
                kind=InsightKind.CUSTOM,
                support_kind=SupportKind.SYNTHESIS,
                relevance=2,
                evidence_ids=[first],
            ),
        ]

    return LensExtractionOutput(lens_key=lens_key, insufficient_evidence=False, items=items)


class MockLlmAdapter:
    """Adaptador determinístico sem rede para testes e CI."""

    provider_name: str = "mock"

    def __init__(
        self,
        mode: str = "valid",
        model_name: str = "mock-lenses-v1",
        budget_cost_per_call: float = 0.50,
    ) -> None:
        self.mode = mode
        self.model_name = model_name
        self.budget_cost_per_call = budget_cost_per_call
        self.calls = 0

    def generate_json(
        self,
        system_prompt: str,
        user_prompt: str,
        schema: dict[str, Any] | None = None,
    ) -> LlmResponse:
        del schema
        self.calls += 1
        tokens_in = max(1, (len(system_prompt) + len(user_prompt)) // 4)

        if self.mode == "always_invalid_json":
            return LlmResponse(
                raw_text="{invalid json",
                tokens_in=tokens_in,
                tokens_out=4,
                cost_estimate=0.0,
                provider=self.provider_name,
                model=self.model_name,
            )

        if self.mode == "invalid_json_once" and self.calls == 1:
            return LlmResponse(
                raw_text="{invalid json",
                tokens_in=tokens_in,
                tokens_out=4,
                cost_estimate=0.0,
                provider=self.provider_name,
                model=self.model_name,
            )

        lens_key = _extract_lens_key(system_prompt, user_prompt)
        segment_ids = _SEGMENT_ID_RE.findall(user_prompt)

        if self.mode == "fabricated_evidence":
            output = LensExtractionOutput(
                lens_key=lens_key,
                insufficient_evidence=False,
                items=[
                    ExtractedInsightDraft(
                        title="Afirmação com ID fabricado",
                        claim="Evidência aponta para segmento inexistente.",
                        kind=InsightKind.CONCEPT,
                        support_kind=SupportKind.DIRECT,
                        relevance=3,
                        evidence_ids=[FABRICATED_SEGMENT_ID],
                    )
                ],
            )
            raw_text = json.dumps(output.model_dump(mode="json"), ensure_ascii=False)
            return LlmResponse(
                raw_text=raw_text,
                tokens_in=tokens_in,
                tokens_out=max(1, len(raw_text) // 4),
                cost_estimate=0.0,
                provider=self.provider_name,
                model=self.model_name,
            )

        output = _build_mock_output(lens_key=lens_key, segment_ids=segment_ids)
        raw_text = json.dumps(output.model_dump(mode="json"), ensure_ascii=False)
        cost = self.budget_cost_per_call if self.mode == "budget_test" else 0.0
        return LlmResponse(
            raw_text=raw_text,
            tokens_in=tokens_in,
            tokens_out=max(1, len(raw_text) // 4),
            cost_estimate=cost,
            provider=self.provider_name,
            model=self.model_name,
        )


class OllamaLlmAdapter:
    """Adaptador local-first para Ollama (`http://127.0.0.1:11434/api/chat`)."""

    provider_name: str = "ollama"

    def __init__(
        self,
        base_url: str = DEFAULT_OLLAMA_BASE_URL,
        model_name: str = DEFAULT_OLLAMA_MODEL,
        timeout_seconds: float = 60.0,
        transport: httpx.BaseTransport | None = None,
    ) -> None:
        normalized_url = base_url.rstrip("/")
        parsed = urlsplit(normalized_url)
        hostname = (parsed.hostname or "").lower().rstrip(".")
        if parsed.scheme.lower() not in {"http", "https"} or hostname not in _LOOPBACK_HOSTNAMES:
            raise DestiladorError(
                ErrorCode.FORBIDDEN,
                "OllamaLlmAdapter aceita apenas host de loopback (127.0.0.1, localhost ou ::1).",
                status_code=403,
                retryable=False,
            )
        self.base_url = normalized_url
        self.model_name = model_name
        self.timeout_seconds = timeout_seconds
        self._transport = transport
        self._client: httpx.Client | None = None
        self._client_cm: Any = None

    def _ensure_client(self) -> httpx.Client:
        if self._client is None or self._client.is_closed:
            created: Any = httpx.Client(
                timeout=self.timeout_seconds,
                transport=self._transport,
                trust_env=False,
            )
            if not hasattr(created, "post") and hasattr(created, "__enter__"):
                self._client_cm = created
                self._client = created.__enter__()
            else:
                self._client_cm = None
                self._client = created
        assert self._client is not None
        return self._client

    def close(self) -> None:
        if self._client_cm is not None:
            self._client_cm.__exit__(None, None, None)
            self._client_cm = None
        elif self._client is not None and not self._client.is_closed:
            self._client.close()
        self._client = None

    def __enter__(self) -> OllamaLlmAdapter:
        return self

    def __exit__(self, exc_type: Any, exc: Any, tb: Any) -> None:
        self.close()

    def generate_json(
        self,
        system_prompt: str,
        user_prompt: str,
        schema: dict[str, Any] | None = None,
    ) -> LlmResponse:
        payload: dict[str, Any] = {
            "model": self.model_name,
            "stream": False,
            "format": "json",
            "messages": [
                {"role": "system", "content": system_prompt},
                {"role": "user", "content": user_prompt},
            ],
        }
        if schema is not None:
            payload["format"] = "json"

        try:
            client = self._ensure_client()
            resp = client.post(f"{self.base_url}/api/chat", json=payload)
            resp.raise_for_status()
            data = resp.json()
        except httpx.HTTPError as exc:
            raise DestiladorError(
                ErrorCode.SERVICE_UNAVAILABLE,
                "Serviço Ollama local indisponível.",
                status_code=503,
                retryable=True,
            ) from exc
        except ValueError as exc:
            raise DestiladorError(
                ErrorCode.SERVICE_UNAVAILABLE,
                "Resposta inválida recebida do Ollama local.",
                status_code=503,
                retryable=True,
            ) from exc

        message = data.get("message") if isinstance(data, dict) else None
        raw_text = str((message or {}).get("content") or "")
        tokens_in = int(data.get("prompt_eval_count") or 0) if isinstance(data, dict) else 0
        tokens_out = int(data.get("eval_count") or 0) if isinstance(data, dict) else 0

        return LlmResponse(
            raw_text=raw_text,
            tokens_in=tokens_in,
            tokens_out=tokens_out,
            cost_estimate=0.0,
            provider=self.provider_name,
            model=self.model_name,
        )


class RemoteLlmAdapter:
    """Adaptador remoto estritamente opt-in com consentimento explícito e BudgetGuard."""

    def __init__(
        self,
        endpoint_url: str,
        api_key: str | None = None,
        remote_consent_granted: bool = False,
        budget_guard: BudgetGuard | None = None,
        estimated_cost_usd: float = 0.01,
        actual_cost_usd: float | None = None,
        provider_name: str = "remote",
        model_name: str = "remote-default",
        timeout_seconds: float = 60.0,
        transport: httpx.BaseTransport | None = None,
    ) -> None:
        self.endpoint_url = endpoint_url
        self._api_key = api_key
        self.remote_consent_granted = remote_consent_granted
        self.budget_guard: BudgetGuard = (
            budget_guard
            if budget_guard is not None
            else BudgetGuard(max_cost_usd=DEFAULT_REMOTE_MAX_COST_USD)
        )
        self.estimated_cost_usd = estimated_cost_usd
        self.actual_cost_usd = actual_cost_usd
        self.provider_name = provider_name
        self.model_name = model_name
        self.timeout_seconds = timeout_seconds
        self._transport = transport
        self._client: httpx.Client | None = None

    def _ensure_client(self) -> httpx.Client:
        if self._client is None or self._client.is_closed:
            self._client = httpx.Client(
                timeout=self.timeout_seconds,
                transport=self._transport,
                trust_env=False,
            )
        return self._client

    def close(self) -> None:
        if self._client is not None and not self._client.is_closed:
            self._client.close()
        self._client = None

    def __enter__(self) -> RemoteLlmAdapter:
        return self

    def __exit__(self, exc_type: Any, exc: Any, tb: Any) -> None:
        self.close()

    def generate_json(
        self,
        system_prompt: str,
        user_prompt: str,
        schema: dict[str, Any] | None = None,
    ) -> LlmResponse:
        del schema
        if not self.remote_consent_granted:
            raise DestiladorError(
                ErrorCode.FORBIDDEN,
                "Envio remoto bloqueado: consentimento explícito não concedido.",
                status_code=403,
                retryable=False,
            )
        if not self._api_key or not self._api_key.strip():
            raise DestiladorError(
                ErrorCode.FORBIDDEN,
                "Envio remoto bloqueado: credencial ausente.",
                status_code=403,
                retryable=False,
            )

        self.budget_guard.check_and_reserve(self.estimated_cost_usd)

        payload: dict[str, Any] = {
            "model": self.model_name,
            "response_format": {"type": "json_object"},
            "messages": [
                {"role": "system", "content": system_prompt},
                {"role": "user", "content": user_prompt},
            ],
        }
        headers = {
            "Authorization": f"Bearer {self._api_key}",
            "Content-Type": "application/json",
        }

        try:
            client = self._ensure_client()
            resp = client.post(self.endpoint_url, json=payload, headers=headers)
            resp.raise_for_status()
            data = resp.json()
        except httpx.HTTPError as exc:
            # Contabiliza o custo estimado conservador para impedir furo do teto em erros/timeouts.
            self.budget_guard.record_spend(
                self.estimated_cost_usd, reserved_cost=self.estimated_cost_usd
            )
            raise DestiladorError(
                ErrorCode.SERVICE_UNAVAILABLE,
                "Provedor remoto indisponível.",
                status_code=503,
                retryable=True,
            ) from exc
        except ValueError as exc:
            # Resposta 200 não-JSON pode já ter sido cobrada pelo provedor.
            self.budget_guard.record_spend(
                self.estimated_cost_usd, reserved_cost=self.estimated_cost_usd
            )
            raise DestiladorError(
                ErrorCode.SERVICE_UNAVAILABLE,
                "Resposta inválida recebida do provedor remoto.",
                status_code=503,
                retryable=True,
            ) from exc

        choices = data.get("choices") if isinstance(data, dict) else None
        raw_text = ""
        if isinstance(choices, list) and choices:
            first_choice = choices[0] if isinstance(choices[0], dict) else {}
            message = first_choice.get("message") if isinstance(first_choice, dict) else {}
            if isinstance(message, dict):
                raw_text = str(message.get("content") or "")

        usage = data.get("usage") if isinstance(data, dict) else None
        tokens_in = int((usage or {}).get("prompt_tokens") or 0) if isinstance(usage, dict) else 0
        tokens_out = (
            int((usage or {}).get("completion_tokens") or 0) if isinstance(usage, dict) else 0
        )

        cost = self.actual_cost_usd if self.actual_cost_usd is not None else self.estimated_cost_usd
        self.budget_guard.record_spend(cost, reserved_cost=self.estimated_cost_usd)

        return LlmResponse(
            raw_text=raw_text,
            tokens_in=tokens_in,
            tokens_out=tokens_out,
            cost_estimate=cost,
            provider=self.provider_name,
            model=self.model_name,
        )
