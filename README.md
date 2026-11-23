# PI4-Database — migrações do primeiro incremento

Estado em 12/11/2026: esquema mínimo para ensaio local de persistência, autorizado nesta sessão. Não é o modelo definitivo de produção. Sem execução no DIESTGV.

## Modelo implementado

`pi4.clinics` → `pi4.orders` → `pi4.works` → `pi4.work_stages`.
`pi4.work_types` → `pi4.work_type_stages` alimenta as cópias históricas.
`pi4.schema_migrations` regista nome, SHA-256 e instante de aplicação.

A encomenda guarda nomes obrigatórios de médico/paciente, clínica opcional e instante técnico. Nomes não são únicos nem geram cadastros. Uma clínica não exige conta. Cada trabalho guarda nome do tipo e etapas copiadas; alterações do catálogo não afetam os snapshots. UUIDs são gerados pela API, sem extensão PostgreSQL necessária.

A migração `migrations/001_order_capture.sql` cria PKs/FKs, posições únicas, verificações de nomes, triggers diferidas que exigem trabalhos e etapas no commit, proteção de snapshots e coordenação de locks com edições de etapas do catálogo. Não inclui estados, prazos, urgência, entrega, anatomia, sessões ou autoria. Os dados não são apagados automaticamente; a política de retenção continua pendente.

## Instalação e migração

Node 22.18+ ou 24, npm e PostgreSQL. Validado com PostgreSQL 18.4. Dependências fixadas no lockfile:

```powershell
Set-Location D:\GitHub\PI4-Database
npm.cmd ci --ignore-scripts
```

Para o ensaio automático sem configurar credenciais existentes, seguir o runner `node scripts/test-local-postgres.mjs` de PI4-API. Este cria e desliga um cluster isolado, sem tocar no serviço já instalado. É o caminho usado na validação desta sessão.

Para manter uma base local de desenvolvimento, um administrador PostgreSQL pode criar roles e base novos. Os comandos abaixo são instruções manuais, **não foram executados na instância existente**. Verificar primeiro se os nomes já existem; não substituir roles/bases existentes. Não usar o host DIESTGV.

```powershell
& 'D:\PostgreSQL\18\bin\psql.exe' -h 127.0.0.1 -U postgres -W -d postgres
```

No psql, depois de verificar os nomes com `\du` e `\l`:

```sql
CREATE ROLE pi4_migrator LOGIN;
\password pi4_migrator
CREATE ROLE pi4_runtime LOGIN;
\password pi4_runtime
CREATE DATABASE pi4_dev OWNER pi4_migrator;
```

Criar `.env` a partir de `.env.example` apenas se ainda não existir. Por omissão, `DB_TARGET=local` usa `DATABASE_URL` com `pi4_migrator`, password local (codificada para URL quando necessário), host literal `127.0.0.1`, porta da instância local e base `pi4_dev`. Não versionar `.env`.

Para selecionar explicitamente Neon, definir `DB_TARGET=neon` e preencher `NEON_DATABASE_URL` com a URL PostgreSQL do painel Neon. O runner exige endpoint `.neon.tech`, credenciais, base de dados e `sslmode=require` ou `sslmode=verify-full`; a ligação usa TLS com verificação do certificado. O runner valida apenas a URL correspondente ao destino selecionado e nunca recorre à URL do outro destino. Ao executar a partir de `PI4-Database`, o `.env` carregado é o desta pasta; o `.env` de PI4-API não é carregado.

```powershell
npm.cmd run migrate
```

Para `DB_TARGET=local`, o runner recusa hosts remotos, nomes de base fora de `pi4_*` e parâmetros adicionais na URL. Para `DB_TARGET=neon`, aceita apenas endpoints Neon com TLS seguro validado; não há fallback entre destinos. Aplica ficheiros SQL ordenados numa transação com advisory lock; repetição não reaplica ficheiros e checksum diferente interrompe. Falhas fazem rollback. Migrações futuras são novos ficheiros `003_*.sql`, etc.; nunca editar uma já aplicada. Não existe rollback destrutivo/down automático nem seed automático.

Após migrar, ligar ao `pi4_dev` como proprietário e conceder apenas os acessos necessários à role de runtime:

```sql
GRANT CONNECT ON DATABASE pi4_dev TO pi4_runtime;
GRANT USAGE ON SCHEMA pi4 TO pi4_runtime;
GRANT SELECT ON pi4.users, pi4.user_roles, pi4.clinic_memberships, pi4.collaborator_permissions TO pi4_runtime;
GRANT SELECT, INSERT, UPDATE ON pi4.auth_sessions TO pi4_runtime;
GRANT SELECT ON pi4.clinics, pi4.work_types, pi4.work_type_stages TO pi4_runtime;
GRANT SELECT, INSERT ON pi4.orders, pi4.works, pi4.work_stages TO pi4_runtime;
```

As migrations 001 e 002 são consumidas pela API local: 001 guarda encomendas/trabalhos e snapshots; 002 guarda identidades, perfis e sessões. A API verifica autorização e âmbito de clínica nas rotas; os grants não implementam autorização por utilizador/clínica. Estas permissões são instruções manuais e não foram aplicadas nesta auditoria. Separação de roles, TLS, backups e permissões no DIESTGV exigem validação D11 e autorização própria.

## Testes executados

`npm.cmd test` executa os testes unitários de seleção/validação de destinos e TLS sem ligar a uma base de dados.

A suite em `../PI4-API/test/persistence.test.ts` aplica exatamente esta migração sobre PostgreSQL real. Verifica instalação vazia, segunda aplicação sem alterações, rejeição de checksum alterado, atomicidade, FKs, nomes obrigatórios, trabalhos/etapas obrigatórios no commit e snapshots preservados. As fixtures sintéticas são criadas pela suite; não há dados reais ou cópia do protótipo.

Resultado: nove cenários de integração passaram em 12/11/2026. O cluster de teste foi desligado; logs/dados sintéticos permanecem numa pasta ignorada de PI4-API. Não houve teste de backup/restauro ou execução remota.

## Limites e evolução

Não concluir DB-01/02/03 integralmente com este incremento. O modelo definitivo precisa das decisões identificadas em `../PI4-Web/planning/architecture/OPEN-DECISIONS.md`, sobretudo identidade, estados/prazos, visibilidade, anatomia, entrega/cancelamento e idempotência. O catálogo atual usa cópias históricas e locks; versões publicadas, histórico de ator e idempotência ainda não existem. A01–A09 são a referência de requisitos confirmados, com o recorte explícito desta sessão.

Nenhum push, Issue, alteração remota ou migração no servidor DIESTGV foi realizado.

## Alinhamento local API/Database (2026-11-23)

A API usa as tabelas de autenticação da migration `002_auth_sessions.sql` e as tabelas de encomendas/trabalhos de `001_order_capture.sql`. No incremento local atual, `GET /api/v1/work-types` lê apenas tipos ativos; não existem tabelas de médicos, pacientes ou materiais. Estado de encomenda e transições de etapa continuam fora do schema. As rotas montadas aceitam ADMIN global e CLINIC da própria clínica; COLLABORATOR não opera encomendas. A API não executa migrations ao arrancar. Os GRANTs acima são uma proposta manual e não foram aplicados.
