# Handover & Relatório de Validação — Migration 014 & Staging Setup

**Destinatário:** Dinis / Equipa de Desenvolvimento PI4  
**Repositório:** `D:\GitHub\PI4-Database`  
**Branch:** `feature/neon-014-and-cms-renumber`  
**Data de Validação:** 23 de Dezembro de 2026  

---

## 1. Estado Atual e Contexto

**Atualização P0.2 de 27/12/2026.** A 014 e os restantes ficheiros 001–016 estão intactos. A instalação e o provisionamento foram validados em PostgreSQL 18 local descartável. Falta a confirmação do estado da Neon. Os resultados da secção 3 são o registo histórico de 23/12.

Para repetir o teste local no Windows, executar na raiz de PI4-Database, com as dependências Node instaladas e o repositório PI4-Django ao lado.

```powershell
npm.cmd test
$env:POSTGRES_BIN = 'D:\PostgreSQL\18\bin'
& '..\PI4-Django\.venv\Scripts\python.exe' test/staging_postgres.py
```

O teste cria um cluster isolado em loopback, simula o identificador da branch nesse cluster, executa o migrador e o psql reais e usa as verificações de ligação e os cenários HTTP do Django. Não requer credenciais Neon.

- **Migração 014:** `migrations/014_patient_details_odontogram.sql` (SHA-256: `3bb518cf556f9474b84fa2985cbd2067099fce468dd61a142f4b2b795419df68`).
- **Renumeração Local CMS/Access:** Migrações `015_site_revisions.sql` e `016_access_events.sql` mantêm-se bloqueadas na Neon Development (`br-icy-hall-bjuudymk`) através do gate em `scripts/migrate.mjs`.
- **Ambiente de Staging Dedicado:** Criado o script `scripts/migrate-staging.mjs` e o script de runtime `scripts/staging-runtime.sql` apontando exclusivamente para a branch de staging autorizada `br-soft-pine-bjdi08p1` na base de dados `neondb`.

---

## 2. Alterações Realizadas

1. **`migrations/014_patient_details_odontogram.sql`**: Adiciona colunas demográficas/clínicas em `pi4.patients`, restrição única de NIF por clínica, triggers de atualização (`updated_at`), tabela de definição dentária FDI (52 dentes: 32 permanentes + 20 decíduos/primários), tabela `pi4.patient_odontogram`, tabela `pi4.work_teeth`, regras de auditoria e privilégios de menor privilégio.
2. **`scripts/migrate.mjs`**: Portão de segurança rigoroso para Neon Development (`br-icy-hall-bjuudymk`), validação do lote da migration `014`, controlo transacional com advisory lock `(412026, 1)`.
3. O migrador `scripts/migrate-staging.mjs` confere a identidade, o histórico ordenado e os hashes de `scripts/staging-ledger.sql`. A reconstrução destrutiva foi removida. A antiga opção `STAGING_CLEAN_RECONSTRUCTION=true` é recusada.
4. **`scripts/staging-runtime.sql`**: Provisionamento da role `pi4_runtime_staging` com privilégios restritos (escrita desativada no odontograma).
5. **Testes Unitários**:
   - `test/migrate.test.mjs`
   - `test/014_patient_details_odontogram.test.mjs`
   - `test/migrate-staging.test.mjs`

---

## 3. Resultados dos Testes

Executou-se o conjunto completo de testes (`npm.cmd test`):

```text
ℹ tests 21
ℹ suites 0
ℹ pass 21
ℹ fail 0
ℹ cancelled 0
ℹ skipped 0
ℹ todo 0
ℹ duration_ms 250.0071
```

**Todos os 21 testes unitários passaram com sucesso**, validando a integridade dos checksums, os gates de segurança de branches, a validação de URLs, a idempotência e os planos de migração.

---

## 4. Comparação entre `migrate.mjs` (Dev) e `migrate-staging.mjs` (Staging)

| Critério | `scripts/migrate.mjs` (Dev) | `scripts/migrate-staging.mjs` (Staging) |
| :--- | :--- | :--- |
| **Branch Neon Autorizada** | `br-icy-hall-bjuudymk` | `br-soft-pine-bjdi08p1` |
| **Base de Dados** | `neondb` (ou local `pi4_*`) | `neondb` estrito |
| **Modelo de Execução** | Incremental (aplicação até `--to`) | Bootstrap completo ou migração até alvo |
| **Validação Preflight** | Verifica histórico incremental e aliases | Aceita instalação limpa ou histórico canónico verificado. Recusa objetos sem ledger válido e atualização pendente com dados de negócio. A repetição completa só confere o histórico e os ficheiros. |
| **Advisory Lock ID** | `(412026, 1)` | `(412027, 2)` |

---

## 5. Procedimento de Backup (Antes da Execução Remota)

Antes de aplicar qualquer alteração na Neon (Development ou Staging):

1. **Criar Snapshot / Branch de Recuperação (via Neon CLI ou Console):**
   ```powershell
   neon branches create --name backup-dev-before-014 --parent br-icy-hall-bjuudymk
   # ou para staging:
   neon branches create --name backup-staging-before-deploy --parent br-soft-pine-bjdi08p1
   ```
2. Confirmar que a branch/snapshot de restauro está criada e acessível.

---

## 6. Comandos para Aplicar a Migração

### Para Neon Development (`br-icy-hall-bjuudymk`):
```powershell
$env:DB_TARGET = 'neon'
# Definir $env:NEON_DATABASE_URL com a connection string direta (sem pooler, com sslmode=require & channel_binding=require)
node scripts/migrate.mjs --to 014_patient_details_odontogram.sql
```

### Para Staging (`br-soft-pine-bjdi08p1`):

**Antes de qualquer escrita**, selecionar no painel o projeto `withered-term-06684353`, a branch indicada e a base `neondb`. Executar apenas o inventário de leitura com uma conta de gestão.

```sql
BEGIN READ ONLY;
SELECT current_database(), current_setting('neon.branch_id', true) AS branch,
       to_regclass('pi4.schema_migrations') AS ledger,
       to_regrole('pi4_runtime_staging') AS runtime;
SELECT count(*) AS tables_pi4 FROM pg_tables WHERE schemaname = 'pi4';
COMMIT;
```

Parar se a identidade não corresponder. Se existir ledger, consultar `SELECT name, sha256 FROM pi4.schema_migrations ORDER BY name` em modo de leitura e comparar com o manifesto. Tabelas preexistentes com ledger vazio exigem reconciliação separada. Não reconstruir o schema, nem preencher o ledger manualmente. Se já existir a role, verificar o seu estado antes de qualquer tentativa de provisionamento.

Os comandos de alteração abaixo exigem autorização separada, inventário revisto e plano de recuperação. A execução de `staging-runtime.sql` restringe TEMP de PUBLIC em toda a base dedicada e EXECUTE de PUBLIC nas rotinas de pi4. Rever previamente o impacto nas outras roles. O script recusa roles anteriores sem a marca de gestão, roles com privilégios administrativos e ACLs incompatíveis. Usar psql 18 de forma interativa e uma ligação administrativa direta com TLS verificado. A primeira execução pede a senha com `\password`, sem a incluir no comando. Repetir não roda a senha.

```powershell
# STAGING_DATABASE_URL para o Node e um serviço libpq privado para o psql.
node scripts/migrate-staging.mjs 016_access_events.sql
if ($LASTEXITCODE) { throw 'Migração recusada. Rever inventário e ledger.' }
psql -X 'service=pi4-staging-admin' -f scripts/staging-runtime.sql
if ($LASTEXITCODE) { throw 'Provisionamento recusado. Rever permissões.' }
```

O nome `pi4-staging-admin` é um exemplo de serviço libpq local. A validação de privilégios de `scripts/staging-checks.sql` também pode ser executada isoladamente em modo de leitura depois do provisionamento. Manter a escrita do odontograma desativada.

---

## 7. Validações Pós-Migração

Após a execução, numa ligação de leitura à respetiva branch Neon:

1. Verificar número de migrações aplicadas:
   ```sql
   SELECT count(*) FROM pi4.schema_migrations; -- Esperado: 14 (para 014)
   ```
2. Verificar integridade do catálogo dentário FDI:
   ```sql
   SELECT count(*) FROM pi4.tooth_definitions; -- Esperado: 52
   ```
3. Confirmar restrições, índices e colunas em `pi4.patients`.
4. Garantir que as tabelas de site e access events (`015`, `016`) não foram criadas na Neon Development.

---

## 8. Procedimento de Recuperação em Caso de Incidente

- **Falha durante a transação:** O comando executa `ROLLBACK` automático. O ledger permanece inalterado.
- **Falha funcional pós-commit:**
  1. Manter `PI4_ODONTOGRAM_WRITES_ENABLED=false` na aplicação Django.
  2. Restaurar a branch Neon a partir da branch de backup criada previamente no passo 5.
  3. Nunca apagar registos de `schema_migrations` manualmente em produção/staging sem cópia validada.

---

## 9. Riscos e Bloqueios Restantes

- **Escrita Clínica Desativada:** A escrita no odontograma permanece estritamente bloqueada por omissão na API Django (`PI4_ODONTOGRAM_WRITES_ENABLED=false`).
- **Restrição de Rede/Credenciais:** Nenhuma credencial ou connection string está hardcoded no repositório. As variáveis de ambiente devem ser fornecidas de forma segura no ambiente de execução.

---

## 10. Comandos Git Recomendados para Entrega

```powershell
git status
git add docs/NEON-014-HANDOVER.md migrations/ scripts/ test/ package.json
git commit -m "docs(handover): add comprehensive handover report for migration 014 and staging validation"
git push origin feature/neon-014-and-cms-renumber
```
