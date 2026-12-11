# PI4-Database — migrações do primeiro incremento

Estado em 12/11/2026: esquema mínimo para ensaio local de persistência, autorizado nesta sessão. Não é o modelo definitivo de produção. Sem execução no DIESTGV.

## Modelo implementado

`pi4.clinics` → `pi4.orders` → `pi4.works` → `pi4.work_stages`.
`pi4.work_types` → `pi4.work_type_stages` alimenta as cópias históricas.
`pi4.schema_migrations` regista nome, SHA-256 e instante de aplicação.

A encomenda guarda nomes obrigatórios de médico/paciente, clínica opcional e instante técnico. Nomes não são únicos nem geram cadastros. Uma clínica não exige conta. Cada trabalho guarda nome do tipo e etapas copiadas; alterações do catálogo não afetam os snapshots. UUIDs são gerados pela API, sem extensão PostgreSQL necessária.

A migração `migrations/001_order_capture.sql` cria PKs/FKs, posições únicas, verificações de nomes, triggers diferidas que exigem trabalhos e etapas no commit, proteção de snapshots e coordenação de locks com edições de etapas do catálogo. A migration `008_order_status.sql` acrescenta estado à encomenda e limita as transições a `Novo` → `Por aceitar` → `Aceite` → `Em processamento` → `Concluído`; encomendas existentes recebem `Novo`. Não acrescenta prazos, urgência, entrega, anatomia, histórico de alterações ou autoria. Os dados não são apagados automaticamente; a política de retenção continua pendente.

A sequência `003_doctors.sql`, `004_doctors_status.sql` e `005_admin_audit.sql` foi aplicada na Neon development após preflight. As migrations `006_clinics_profile.sql`, `007_order_optional_works.sql` e `008_order_status.sql` ficaram fora dessa aplicação. As propostas ABD continuam em `proposals/` e não são migrations executáveis.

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

Para selecionar explicitamente Neon, definir `DB_TARGET=neon` e preencher `NEON_DATABASE_URL` com a ligação direta (sem `-pooler`) à base `neondb` na branch development `br-icy-hall-bjuudymk`. Usar apenas uma credencial de migração/owner; nunca a role runtime. O runner exige endpoint `.neon.tech`, credenciais, base de dados, TLS validado e porta direta 5432, e confirma a identidade da branch antes de qualquer DDL. A URL pooler é recusada. O runner valida apenas a URL correspondente ao destino selecionado e nunca recorre à URL do outro destino. Ao executar a partir de `PI4-Database`, o `.env` carregado é o desta pasta; o `.env` de PI4-API não é carregado.

Para a sequência autorizada, aplicar primeiro até `004_doctors_status.sql`, verificar o resultado e só depois avançar até `005_admin_audit.sql`:

```powershell
$env:DB_TARGET = "neon"
npm.cmd run migrate -- --to 004_doctors_status.sql
# Confirmar a estrutura e os dados sem escrita antes da etapa seguinte.
npm.cmd run migrate -- --to 005_admin_audit.sql
Remove-Item Env:\DB_TARGET
```

Não execute estes comandos contra production. As credenciais ficam apenas no `.env` local ignorado pelo Git e não devem ser partilhadas por chat.

```powershell
npm.cmd run migrate
```

Para `DB_TARGET=local`, o runner recusa hosts remotos, nomes de base fora de `pi4_*` e parâmetros adicionais na URL. Para `DB_TARGET=neon`, aceita apenas endpoints Neon diretos com TLS seguro validado; não há fallback entre destinos. Aplica ficheiros SQL ordenados numa transação com advisory lock; repetição não reaplica ficheiros e checksum diferente interrompe. Falhas fazem rollback. Migrações futuras começam em `009_*.sql`; nunca editar uma já aplicada. Não existe rollback destrutivo/down automático nem seed automático.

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

## Backoffice Django local

O backoffice Django é uma interface de consulta ao esquema `pi4`: lista encomendas com pesquisa e filtro por estado e mostra os trabalhos e etapas guardados. As páginas exigem uma conta Django da equipa (`is_staff`). Os modelos Django são `managed = False`; o esquema clínico continua a ser criado exclusivamente pelas migrations SQL. As contas e sessões do Django são guardadas numa base SQLite local, separada dos dados clínicos. A ligação PostgreSQL usa a role `pi4_runtime` e os grants de leitura acima. Django não carrega `.env` automaticamente; define as variáveis `PI4_DB_*` no ambiente antes de iniciar o servidor.

Com Python, instalar as dependências e preparar as tabelas locais de autenticação:

```powershell
python -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install -r requirements.txt
python manage.py migrate
python manage.py createsuperuser
```

Configurar `PI4_DB_NAME`, `PI4_DB_USER`, `PI4_DB_PASSWORD`, `PI4_DB_HOST` e `PI4_DB_PORT` no ambiente. Executar primeiro `npm.cmd run migrate` para aplicar o esquema SQL local; depois iniciar a interface:

```powershell
python manage.py runserver
```

Abrir `http://127.0.0.1:8000/`. O Django Admin fica em `/admin/`. O `runserver` destina-se apenas a desenvolvimento local; o portal da clínica e operações de escrita ainda não estão implementados.

## Alinhamento local API/Database (2026-11-23)

O schema inclui a migration `008_order_status.sql` para o estado da encomenda. A API usa as tabelas de autenticação da migration `002_auth_sessions.sql` e as tabelas de encomendas/trabalhos de `001_order_capture.sql`. No incremento local atual, `GET /api/v1/work-types` lê apenas tipos ativos; transições de etapa, prazos, histórico de estado e autoria continuam fora do schema. As rotas montadas aceitam ADMIN global e CLINIC da própria clínica; COLLABORATOR não opera encomendas. A API não executa migrations ao arrancar.
