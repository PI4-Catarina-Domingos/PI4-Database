# Handover & Relatório de Validação — Migration 014 & Staging Setup

**Destinatário:** Dinis / Equipa de Desenvolvimento PI4  
**Repositório:** `D:\GitHub\PI4-Database`  
**Branch:** `feature/neon-014-and-cms-renumber`  
**Data de Validação:** 23 de Dezembro de 2026  

---

## 1. Estado Atual e Contexto

O trabalho relativo à migração `014` (detalhes de pacientes e odontograma FDI) e à infraestrutura de staging Neon encontra-se totalmente implementado, testado e validado localmente.

- **Migração 014:** `migrations/014_patient_details_odontogram.sql` (SHA-256: `3bb518cf556f9474b84fa2985cbd2067099fce468dd61a142f4b2b795419df68`).
- **Renumeração Local CMS/Access:** Migrações `015_site_revisions.sql` e `016_access_events.sql` mantêm-se bloqueadas na Neon Development (`br-icy-hall-bjuudymk`) através do gate em `scripts/migrate.mjs`.
- **Ambiente de Staging Dedicado:** Criado o script `scripts/migrate-staging.mjs` e o script de runtime `scripts/staging-runtime.sql` apontando exclusivamente para a branch de staging autorizada `br-soft-pine-bjdi08p1` na base de dados `neondb`.

---

## 2. Alterações Realizadas

1. **`migrations/014_patient_details_odontogram.sql`**: Adiciona colunas demográficas/clínicas em `pi4.patients`, restrição única de NIF por clínica, triggers de atualização (`updated_at`), tabela de definição dentária FDI (52 dentes: 32 permanentes + 20 decíduos/primários), tabela `pi4.patient_odontogram`, tabela `pi4.work_teeth`, regras de auditoria e privilégios de menor privilégio.
2. **`scripts/migrate.mjs`**: Portão de segurança rigoroso para Neon Development (`br-icy-hall-bjuudymk`), validação do lote da migration `014`, controlo transacional com advisory lock `(412026, 1)`.
3. **`scripts/migrate-staging.mjs`**: Migrador dedicado a Staging (`br-soft-pine-bjdi08p1`), validação estrita de URLs Neon, pré-flight checks de ledger limpo e ausência de dados de negócio, com suporte opcional a reconstrução limpa (`STAGING_CLEAN_RECONSTRUCTION=true`).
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
| **Validação Preflight** | Verifica histórico incremental e aliases | Exige ledger limpo / sem dados de negócio (ou `cleanReconstruction`) |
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
```powershell
# Definir $env:STAGING_DATABASE_URL com a connection string de staging
node scripts/migrate-staging.mjs
```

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
