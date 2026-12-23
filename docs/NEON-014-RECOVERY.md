# Plano de Aplicação, Validação e Recuperação — Migration 014 (Neon Development)

> **Estado:** Preparado localmente. **Não aplicar** na Neon Development partilhada (`br-icy-hall-bjuudymk`) sem autorização explícita da equipa.

## 1. Identificação do artefacto

- Ficheiro: `migrations/014_patient_details_odontogram.sql` (origem: `origin/feature/patients-odontogram` @ `b5ba4bb`, Dinis-Alves1)
- Formato: `7025` bytes, finais de linha `LF`
- SHA-256 esperado: `3bb518cf556f9474b84fa2985cbd2067099fce468dd61a142f4b2b795419df68`
- Migrations locais posteriores (`015_site_revisions.sql`, `016_access_events.sql`): **mantêm-se bloqueadas** na Neon Development pelo gate em `scripts/migrate.mjs`.

## 2. Mecanismo de recuperação (antes da execução)

1. Confirmar em leitura que a ligação direta (`NEON_DATABASE_URL`, sem `-pooler`, `sslmode=require`, `channel_binding=require`) aponta para:
   - `current_database() = 'neondb'`
   - `current_setting('neon.branch_id', true) = 'br-icy-hall-bjuudymk'`
   - `pi4.schema_migrations` tem exatamente `13` registos (`001`–`013`).
2. **Ponto de recuperação obrigatório na Neon** (executar antes de qualquer DDL):
   - Criar um **snapshot** ou uma **branch de recuperação** a partir da branch `development` (`br-icy-hall-bjuudymk`), p. ex. `backup/dev-before-014-YYYYMMDD`, via consola Neon ou CLI (`neon branches create --name backup-dev-before-014 --parent br-icy-hall-bjuudymk`).
   - Confirmar a existência da branch/snapshot de restauro antes de executar o migrador.
3. **Proteção transacional:** `scripts/migrate.mjs` executa a migration `014` numa única transação (`BEGIN` + `pg_advisory_xact_lock(412026, 1)` + `COMMIT`) com `ROLLBACK` automático em caso de erro.

## 3. Execução (apenas após autorização explícita)

A partir da raiz de `PI4-Database` (sem expor o valor de `NEON_DATABASE_URL` em logs ou histórico):

```powershell
$env:DB_TARGET = 'neon'
node scripts/migrate.mjs --to 014_patient_details_odontogram.sql
```

O resultado esperado é:

```json
{"target":"neon","applied":["014_patient_details_odontogram.sql"]}
```

Uma repetição idempotente deve devolver:

```json
{"target":"neon","applied":[]}
```

## 4. Verificação pós-aplicação (leitura apenas)

Executar numa nova ligação de leitura à branch `br-icy-hall-bjuudymk`:

- `SELECT count(*) FROM pi4.schema_migrations;` → `14`
- `SELECT sha256 FROM pi4.schema_migrations WHERE name = '014_patient_details_odontogram.sql';` → `3bb518cf556f9474b84fa2985cbd2067099fce468dd61a142f4b2b795419df68`
- `SELECT count(*) FROM pi4.tooth_definitions;` → `52` (32 `PERMANENT` + 20 `PRIMARY`)
- Confirmar existência de `pi4.patient_odontogram`, `pi4.work_teeth`, índice `pi4.patients_clinic_nif_unique_idx`, triggers `patients_touch` e `patient_odontogram_touch`.
- Confirmar colunas opcionais em `pi4.patients`: `gender`, `age`, `birth_date`, `phone`, `email`, `nif`, `notes`, `updated_at`.
- Confirmar que `pi4.site_revisions`, `pi4.site_media` e `pi4.access_events` **não** foram criadas.
- Confirmar privilégios mínimos efetivos de `pi4_runtime_development` (e ausência de `CREATE` no schema `pi4` ou privilégios em `pi4.schema_migrations`).
- Confirmar na API Django que `PI4_ODONTOGRAM_WRITES_ENABLED` permanece `false` por omissão (`GET /api/v1/odontogram/capabilities` devolve `"odontogramWritesEnabled": false`, e `PUT` devolve `403 ODONTOGRAM_WRITES_DISABLED`).

## 5. Recuperação em caso de incidente

- **Falha antes do `COMMIT`:** a transação executa `ROLLBACK` automático. Confirmar `SELECT count(*) FROM pi4.schema_migrations;` = `13` e que nenhuma tabela nova permaneceu.
- **Falha funcional após o `COMMIT`:**
  1. Manter `PI4_ODONTOGRAM_WRITES_ENABLED=false` na API.
  2. Avaliar correção para a frente por nova migration (`017_...`) se os dados existentes estiverem íntegros.
  3. Se for necessário reverter o estado completo, restaurar a branch `development` a partir da branch/snapshot de recuperação criada no passo 2 (sem apagar dados clínicos ou históricos antes de validar a cópia).
  4. **Nunca** executar `DELETE FROM pi4.schema_migrations` nem `DROP TABLE` manual diretamente na branch partilhada sem autorização e backup validado.

## 6. Nota sobre escrita clínica

A aplicação do schema `014` **não** autoriza automaticamente a escrita clínica do odontograma. A API Django exige `PI4_ODONTOGRAM_WRITES_ENABLED=true` (por omissão `false`) para aceitar `PUT` em `/api/v1/patient-records/<id>/odontogram` e `/api/v1/works/<id>/odontogram`.
