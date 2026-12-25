# Destilador API (F0 / PR-01)

Documentação inicial dos endpoints da API local do Destilador.

## Base URL padrão

`http://127.0.0.1:8765`

## Endpoints disponíveis em F0 / PR-01

- `GET /v1/health`: retorna o estado da API, versão da aplicação (`APP_VERSION`), versão da API (`v1`) e disponibilidade básica de componentes locais (`sqlite_fts5`, `ffmpeg`, `ffprobe`, `asr_faster_whisper`), sem expor segredos.
- `GET /v1/docs`: Swagger UI gerado pelo FastAPI.
- `GET /v1/openapi.json`: esquema OpenAPI da instância local.

Autenticação local, persistência e rotas de ingestão/processamento entram a partir de **PR-02**.
