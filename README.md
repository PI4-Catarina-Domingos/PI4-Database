# PI4-Database — DB-05 e OP-01

A base DB-05 inclui as migrations 001–010 e as permissões de `scripts/db05-runtime.sql`. A 006 acrescenta o perfil e a morada da clínica, a 007 permite encomendas sem trabalhos e a 008 define o estado. A 009 captura as etapas no servidor, protege o histórico e valida a entrada de encomendas. A 010 fornece as quatro views de consulta e a procedure de revogação auditada.

O ledger usa SHA-256 dos bytes dos ficheiros. Respeitar os finais de linha definidos em `.gitattributes`, incluindo nas migrações antigas. Não reformate SQL já aplicado.

## OP-01 em PostgreSQL isolado e na Neon development

- `011_patients.sql` cria fichas com UUID, clínica, nome, estado e revisão. O vínculo à encomenda é opcional. O trigger preserva o nome no momento da captura. Não há associação automática de homónimos ou alteração de encomendas antigas.
- `012_operational_workflow.sql` promove a proposta de execuções e elegibilidade. A procedure `pi4.submit_order` aceita uma encomenda com trabalhos e abre uma execução por etapa. A primeira fica disponível. Alterações válidas de execução atualizam o estado agregado da encomenda.
- `013_operational_collaboration.sql` promove as notas, os metadados de documentos privados e as notificações. Os ficheiros ficam fora da área pública e da base de dados.
- `014_patient_details_odontogram.sql` acrescenta os campos clínicos/demográficos opcionais em `pi4.patients` (`gender`, `age`, `birth_date`, `phone`, `email`, `nif`, `notes`, `updated_at` com trigger `patients_touch` e índice único por clínica `patients_clinic_nif_unique_idx`), cria o catálogo `pi4.tooth_definitions` (52 códigos FDI: 32 permanentes `11–48` e 20 decíduos `51–85`), as tabelas `pi4.patient_odontogram` e `pi4.work_teeth`, alarga a auditoria (`PATIENT`, `PATIENT_ODONTOGRAM`, `WORK_TOOTH`) e concede privilégios mínimos por coluna às roles `pi4_runtime_development` e `pi4_runtime`.
- `015_site_revisions.sql` (renumerada de `014_site_revisions.sql` local não publicada) cria `pi4.site_media` e `pi4.site_revisions` para rascunhos, publicação, histórico e restauro do CMS. Bloqueada na Neon development nesta fase.
- `016_access_events.sql` (renumerada de `015_access_events.sql` local não publicada) cria `pi4.access_events` para auditoria de metadados de acesso sem copiar conteúdo clínico. Bloqueada na Neon development nesta fase.

Na Neon development, o alvo explícito `--to 013_operational_collaboration.sql` aceita apenas a sequência completa desde 010 ou uma repetição sem alterações. O migrador inclui `scripts/op01-runtime.sql` na mesma transação ao aplicar 011–013. O alvo explícito `--to 014_patient_details_odontogram.sql` aceita apenas a base `001–013` já validada com unicamente a `014` pendente (ou repetição sem alterações). Alvos parciais 011 e 012 e versões posteriores a 014 (`015`, `016` e futuras) continuam bloqueados. O plano de aplicação, validação e recuperação da `014` está em `docs/NEON-014-RECOVERY.md`. O SQL valida os privilégios por nome de role. Após o commit, verificar também os acessos com uma nova ligação de runtime. A conta de gestão não precisa de assumir a identidade de runtime. A role de execução não pode escrever diretamente o estado da encomenda, inserir execuções, alterar eventos ou criar notificações. Aplicar os ficheiros SQL não inscreve colaboradores nem ativa encomendas.

Para validar, executar `python scripts/test-core-postgres.py --web` em PI4-Django. A opção `--db05` fixa o limite em 010 para ensaiar o cliente anterior à ativação. O ensaio normal também verifica a atualização desde 005 e 010, a falha em 013 com rollback de toda a sequência nova, a rejeição de checksum incorreto e a repetição sem alteração.

As intervenções na development exigem autorização explícita. Reconfirmar branch e hashes, preparar um ponto de recuperação, prever locks na criação de índices e validação de constraints e testar os grants separadamente. Manter a opção operacional desligada durante a intervenção. Em caso de falha antes do commit, reverter a transação. Após o commit, suspender as escritas novas e corrigir por nova migration ou restaurar numa branch de recuperação para validação. Preservar os snapshots e os documentos.

### Ativação na development

A ativação é separada da migração. Confirmar os 13 checksums, a integridade dos dados e do catálogo e as permissões com a conta de execução. Só depois de validar a instalação, executar numa única sessão de gestão da development e numa transação com interrupção em caso de erro. Em psql, a partir da raiz deste repositório, usar a sequência seguinte.

```sql
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL pi4.workflow_request = 'on';
\i scripts/op01-workflow.sql
COMMIT;
```

Para desativar, repetir com `'off'`. O script confirma a branch e concede ou retira apenas `EXECUTE` na procedure `pi4.submit_order(uuid,uuid,text)` à role `pi4_runtime_development` em `neondb`. A aplicação consulta esta permissão, reservada para a ativação. A desativação preserva os dados e o histórico. Verificar de seguida as capacidades na API.

## Modelo implementado

`pi4.clinics` → `pi4.orders` → `pi4.works` → `pi4.work_stages`.
`pi4.work_types` → `pi4.work_type_stages` alimenta as cópias históricas.
`pi4.schema_migrations` regista nome, SHA-256 e instante de aplicação.

A encomenda guarda nomes obrigatórios de médico/paciente, clínica opcional e instante técnico. Nomes não são únicos nem geram cadastros. Uma clínica não exige conta. Cada trabalho guarda nome do tipo e etapas copiadas; alterações do catálogo não afetam os snapshots. UUIDs são gerados pela API, sem extensão PostgreSQL necessária.

A migração `migrations/001_order_capture.sql` cria PKs/FKs, posições únicas, verificações de nomes, triggers diferidas que exigem trabalhos e etapas no commit, proteção de snapshots e coordenação de locks com edições de etapas do catálogo. A migration `008_order_status.sql` acrescenta estado à encomenda e limita as transições a `Novo` → `Por aceitar` → `Aceite` → `Em processamento` → `Concluído`; encomendas existentes recebem `Novo`. Não acrescenta prazos, urgência, entrega, anatomia, histórico de alterações ou autoria. Os dados não são apagados automaticamente; a política de retenção continua pendente.

## Instalação e migração

Node 22.18+ ou 24, npm e PostgreSQL. Validado com PostgreSQL 18.4. Dependências fixadas no lockfile:

```powershell
Set-Location D:\GitHub\PI4-Database
npm.cmd ci --ignore-scripts
```

Para testar com PostgreSQL isolado executar `python scripts/test-core-postgres.py` a partir de PI4-Django, no respetivo ambiente virtual. O runner verifica instalação limpa, atualização desde 005, repetição, permissões e integração HTTP. A opção `--web` acrescenta o cliente React.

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

Confirmar o destino local antes de correr o migrador. Não apontar a production.

```powershell
npm.cmd run migrate
```

Para `DB_TARGET=local`, o runner recusa hosts remotos, nomes de base fora de `pi4_*` e parâmetros adicionais na URL. Para `DB_TARGET=neon`, aceita apenas endpoints Neon diretos com TLS seguro validado; não há fallback entre destinos. Aplica ficheiros SQL ordenados numa transação com advisory lock; repetição não reaplica ficheiros e checksum diferente interrompe. Falhas fazem rollback. Migrações futuras começam em `014_*.sql`. Nunca editar uma já aplicada. Não existe rollback destrutivo/down automático nem seed automático.

A política DB-05 para a role de aplicação está em `scripts/db05-runtime.sql`. O script valida a branch ou os clusters de teste previstos e pressupõe os grants anteriores. A captura automática das etapas dispensa INSERT direto em work_stages. O runtime de development não pode atualizar o estado das encomendas nem modificar o histórico administrativo.

### Histórico do primeiro incremento

#### Testes executados

`npm.cmd test` executa os testes unitários de seleção/validação de destinos e TLS sem ligar a uma base de dados.

A suite em `../PI4-API/test/persistence.test.ts` aplica exatamente esta migração sobre PostgreSQL real. Verifica instalação vazia, segunda aplicação sem alterações, rejeição de checksum alterado, atomicidade, FKs, nomes obrigatórios, trabalhos/etapas obrigatórios no commit e snapshots preservados. As fixtures sintéticas são criadas pela suite; não há dados reais ou cópia do protótipo.

Resultado: nove cenários de integração passaram em 12/11/2026. O cluster de teste foi desligado; logs/dados sintéticos permanecem numa pasta ignorada de PI4-API. Não houve teste de backup/restauro ou execução remota.

#### Limites e evolução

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
