# ADR 0004 — Autenticação local em loopback e pareamento Android

- **Status:** Proposta (F0 / PR-01) — **requer revisão humana antes de implementar (§16)**
- **Data:** 2026-12-24
- **Relacionado a:** §4.3, §8, §10, §14 (AC-14, AC-15, AC-17), `DECISOES.md`

## Contexto
O Destilador expõe uma API HTTP local (`FastAPI`) consumida pelo cliente Windows (mesma máquina) e, opcionalmente, pelo cliente Android (em rede privada). A API manipula mídias privadas, transcrições, exportações e disparadores de processamento. A especificação proíbe abrir porta pública, exige autenticação por rota, proíbe privilégios administrativos e proíbe armazenar segredos em SQLite, arquivos de exemplo, logs ou histórico Git.

## Decisão
1. **Binding padrão somente em loopback:**
   - No Windows, a API escuta exclusivamente em `127.0.0.1:8765` por padrão.
   - Acesso remoto fica **desligado por padrão**.
2. **Autenticação local obrigatória por sessão:**
   - Todas as rotas `/v1/*` (exceto `GET /v1/health` mínimo, sem dados sensíveis ou segredos) exigem token Bearer válido em header `Authorization` (nunca em query string de URL).
   - O cliente Windows obtém/usa um token local de sessão protegido por permissões do usuário e armazenado no **OS credential store** (Windows Credential Manager).
3. **Pareamento explícito para cliente Android:**
   - Quando o usuário habilita explicitamente acesso pela rede privada:
     - Exige **LAN privada protegida por TLS** (ex.: certificado local fixado/confiado no pareamento) **ou túnel privado autenticado** (ex.: Tailscale/WireGuard), nunca HTTP em texto claro na internet ou porta pública.
     - O Windows gera um **código de pareamento temporário** (TTL curto, uso único).
     - Após troca válida, emite um **token de dispositivo revogável** com escopo identificado por dispositivo (`device_id`).
     - O usuário pode listar e revogar dispositivos pareados nas Configurações (Tela 10).
   - O Android armazena apenas o token revogável no keystore do sistema operacional (Android Keystore).
4. **Armazenamento de segredos:**
   - Segredos (token local, tokens de pareamento/revogação, eventuais chaves de API de provedor remoto opt-in) vivem exclusivamente no **OS credential store**.
   - **Nunca** armazenar segredos em SQLite, `.env` versionado, arquivos de configuração em texto plano, URLs ou logs estruturados (logs redigem headers `Authorization` e chaves).
   - Na UI, tokens nunca são exibidos por completo após criação.
5. **Controles complementares:**
   - CORS restrito, rate limiting nas rotas de pareamento/autenticação, respostas de erro padronizadas sem stack trace nem caminho absoluto.
   - `GET /v1/health` retorna apenas status/versão/capacidades não sensíveis.

## Consequências
- **Positivas:**
  - Superfície de ataque mínima no uso padrão (loopback-only).
  - Revogação granular por dispositivo Android sem resetar credenciais do desktop.
  - Conformidade com os requisitos de segredo e privacidade de §10 e AC-14/AC-17.
- **Negativas / Riscos:**
  - Provisionamento e validação de TLS em LAN privada (certificado local vs túnel privado) adicionam complexidade operacional no piloto Android (F4 / PR-09).
  - Requer revisão humana obrigatória de código de autenticação, geração/rotação de tokens e política de revogação antes do merge (§16).
  - Se o OS credential store não estiver acessível no ambiente headless/CI, os testes devem usar adaptador em memória isolado sem vazar para produção.
