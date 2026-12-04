# PI4 · ABD Database Logic

## Inventário inicial

O catálogo de `pi4_dev`, em PostgreSQL 18.4, foi consultado numa transação de leitura. O ledger continha `001_order_capture.sql`, `002_auth_sessions.sql` e `003_doctors.sql`. O schema `pi4` tinha **4 funções, 7 triggers da aplicação e 48 triggers internos de chaves estrangeiras**. Não continha views, materialized views ou procedures. A última evidência de Neon development consta do Administrative Release de 02/12/2026 e indica 001 e 002 e as mesmas quatro funções de trigger. O estado atual da Neon fica por reconfirmar após aprovação.

| Repositório | Checkout inspecionado | `origin/main` verificado | Integração observada |
|---|---|---|---|
| PI4-Database | `317c262` | `8f349f8` | A migration remota `005_order_status.sql` declara um trigger e uma função adicionais. A migration 004 de trabalhos opcionais está no Git e remove uma função e dois triggers da 001 quando aplicada. Nenhuma das duas consta do ledger local observado. |
| PI4-Django | `8c93eb7` | `49de61d` | Os handlers Python de administração, clínica e produção são views HTTP. Leem ou escrevem tabelas através de modelos unmanaged. A fundação da Sprint 3.5 aplica autorização no Django e serve snapshots administrativos. |
| PI4-API | `2ea9d4d` | `e6b288b` | O serviço Node usa consultas SQL de encomendas e relatórios de clínicas. As consultas em `queries/clinics_reports.sql` são exemplos parametrizados. O remoto contém código Node de transições que lê `orders.status`. |
| PI4-Web | `e5df15f` em `feature/public-website` | `24f3536` | Os componentes React consomem os contratos HTTP. Os endpoints de administração continuam a ser as entradas do Backoffice. |

| Função em `pi4` | Triggers e tabelas | Finalidade | Código e estado inicial |
|---|---|---|---|
| `ensure_order_has_works()` | `order_requires_works` em `orders`, `preserve_order_works` em `works` | Constraint triggers diferidos verificam que cada encomenda tem trabalho, permitindo inserir os filhos na mesma transação. | [001](../migrations/001_order_capture.sql), confirmada localmente. [004 opcional](../migrations/004_order_optional_works.sql) propõe a remoção destes objetos. |
| `ensure_work_has_stages()` | `work_requires_stages` em `works`, `preserve_work_stages` em `work_stages` | Constraint triggers diferidos exigem snapshots de etapas. | [001](../migrations/001_order_capture.sql), confirmada localmente. |
| `reject_snapshot_mutation()` | `immutable_work_stages` em `work_stages`, `immutable_work_definition` em `works` | Impede a alteração ou remoção de snapshots e a alteração de campos de definição do trabalho. | [001](../migrations/001_order_capture.sql), confirmada localmente. |
| `lock_stage_type()` | `stage_type_lock` em `work_type_stages` | Bloqueia a linha do tipo de trabalho para coordenar alterações do catálogo com a captura. | [001](../migrations/001_order_capture.sql), confirmada localmente. |
| `enforce_order_status_transition()` | `order_status_transition` em `orders` | Valida a sequência de estados do fluxo da equipa de encomendas. | `migrations/005_order_status.sql` em `origin/main@8f349f8`, sem evidência local de aplicação. |
| `admin_audit_changed_fields_valid(text,text,jsonb)` | `CHECK` em `admin_audit_events` | Valida tipos e nomes dos campos alterados por entidade e operação. | [005 administrativa](../proposals/005_admin_audit.sql), proposta da release. |
| `reject_admin_audit_mutation()` | `immutable_admin_audit_events` e `immutable_admin_audit_events_truncate` em `admin_audit_events` | Rejeita `UPDATE`, `DELETE` e `TRUNCATE`. Ambos os triggers estão configurados como `ALWAYS`. | [005 administrativa](../proposals/005_admin_audit.sql), proposta da release. |
| `reject_production_event_mutation()` | `production_events_append_only` em `production_events` | Protege o histórico de produção contra alteração, remoção e truncagem. | [Proposta de execuções da Sprint 3.5](../proposals/2026-12-02-operational-executions.sql), pendente. |

O [inventário SQL](../queries/inventory_pi4_objects.sql) consulta apenas `pg_catalog`. Lista views, materialized views, funções, procedures e triggers com definição, opções e marcação de triggers internos. Os resultados distinguem instalação efetiva de ficheiros apenas versionados.

## Views ABD

As seis primeiras views podem ser instaladas em conjunto sobre 001 e 002. A vista de médicos é independente e requer apenas a 003 original. Cada ficheiro de proposta é executado numa transação no ensaio.

| View em `pi4` | Tabelas e conceitos | Aplicação e resultado no ensaio |
|---|---|---|
| `v_admin_users` | `users`, `user_roles`, `clinic_memberships`, `clinics`, `collaborator_permissions`, `auth_sessions`. `LEFT JOIN`, projeção explícita e `COUNT` correlacionado com `LATERAL`. | Cinco contas preservadas, incluindo uma sem perfil. Apenas uma sessão ativa para a conta com uma válida, uma expirada e outra revogada. Equivalência HTTP exercitada no Django. |
| `v_collaborators` | Reutiliza `v_admin_users` com filtro de perfil. | Dois colaboradores, incluindo um inativo. Preparada para o Backoffice de colaboradores. As permissões apresentadas são descritivas. |
| `v_orders_summary` | `orders`, `clinics`, `works`. `LEFT JOIN` à clínica e contagem correlacionada de trabalhos. | Duas encomendas com dois e um trabalhos. Teste adicional com 004 opcional mostra uma encomenda sem trabalhos com contagem zero. Preparada para consulta interna com autorização por clínica na aplicação. |
| `v_works_summary` | `works`, `work_stages`. Agregação por trabalho sem alterar a cardinalidade e leitura do nome histórico. | Três trabalhos, com dois, um e um snapshots. Pode suportar listas internas de catálogo capturado. |
| `v_work_stages` | `work_stages`, `works`. `JOIN` por FK e projeção dos snapshots com posição e encomenda. | Duas etapas do primeiro trabalho na ordem pedida. Preparada para consulta administrativa de snapshots. |
| `v_dashboard_statistics` | `orders`, `works`, `work_stages`, `users`, `user_roles`. Subconsultas de agregação independentes evitam multiplicar contagens entre relações. | Um resultado `(2, 3, 4, 1)` para encomendas, trabalhos, snapshots e colaboradores ativos. Uma base vazia devolve `(0, 0, 0, 0)`. Métricas do registo técnico e do Backoffice. |
| `v_doctors_clinics` | `doctors`, `doctor_clinics`, `clinics`. `LEFT JOIN` preserva médicos sem associação. | Um médico associado e outro sem clínica. Projetada para leitura interna das ligações persistidas. A 003 basta, pelo que a view inclui as associações guardadas mesmo se uma instalação futura da 004 as marcar inativas. |

Código completo em [views da base 001/002](../proposals/2026-12-02-abd-read-views.sql) e [view de médicos](../proposals/2026-12-02-abd-doctor-clinics-view.sql). O resumo exclui nomes de pacientes, contactos de médicos, hashes e tokens. As vistas administrativas incluem os nomes e emails necessários à listagem e exigem autorização administrativa. A `v_production_status` fica condicionada à estrutura e aos critérios de entrada em produção da Sprint 3.5. Os snapshots capturados apenas descrevem a definição do trabalho.

## Procedimento e operações condicionadas

| Operação | Decisão |
|---|---|
| Revogação explícita de todas as sessões | `pi4.revoke_user_sessions_audited(uuid, uuid)`, com saída `sessions_revoked`. Reúne em uma chamada SQL a verificação de elegibilidade do ator, o lock do utilizador, a atualização em lote e a inserção de um único evento `SESSIONS_REVOKE`. É útil para reproduzir o comando auditado de forma consistente a partir de um serviço interno que já autenticou o ator. |
| Desativação de utilizadores | Manter o serviço Django. A operação coordena o conjunto de administradores ativos, a alteração de perfil e permissões, revogação e eventos. Uma segunda implementação poderia divergir do bloqueio do último administrador. |
| Associação de médicos a clínicas | Manter o serviço Django. A associação integra a validação de médicos e clínicas, a ativação/inativação lógica e os eventos da mesma transação. Qualquer extração exigiria a aprovação e instalação da 004. |
| Aceitação de encomendas | Condicionada à equipa responsável. A regra remota de transição é de integridade e é insuficiente para decidir quem pode aceitar ou ativar produção. Candidato após aprovação do contrato de autorização e resolução do ordinal 005. |
| Início, pausa, retoma e conclusão de etapas | Condicionados a `production_workflows`, `stage_executions`, `stage_pauses` e `production_events` e às decisões D03, D04/D26, D06, D13 e D24 no contrato operacional. Um eventual procedimento deve bloquear o trabalho e a execução, validar estado, revisão e assignee, exigir justificação na pausa, registar o evento e disponibilizar somente a sucessora aprovada. |

O [código da revogação](../proposals/2026-12-02-abd-audited-session-revocation.sql) usa `users`, `user_roles`, `auth_sessions` e `admin_audit_events`. Exercita PL/pgSQL, `PERFORM ... FOR UPDATE`, `RAISE`, `GET DIAGNOSTICS ROW_COUNT`, DML e o `OUT` de `CALL`. Revoga sessões ainda sem marca de revogação, incluindo as expiradas, como o serviço atual. Uma nova chamada bem-sucedida devolve zero e continua a produzir o evento para esse pedido explícito. Uma falha de inserção reverte a atualização. `CALL` participa na transação do chamador, que decide commit ou rollback.

O procedimento confia no serviço chamador para autenticar a sessão Web e passar o UUID real do ator a partir da sessão. O teste usa um role de comando isolado. Autorizar `EXECUTE` sobre a rotina para um cliente de dados permitiria a esse cliente apresentar um UUID de administrador existente. Em eventual adoção, o grant deverá ser exclusivamente para um role técnico de um serviço confiável e a autorização e CSRF continuam no Django. A proposta não muda o `POST /api/v1/admin/users/{id}/sessions/revoke` nem a configuração da auditoria. Uma integração futura pode parametrizar a chamada dentro da transação do Django.

```python
with transaction.atomic(), connection.cursor() as cursor:
    cursor.execute(
        "CALL pi4.revoke_user_sessions_audited(%s, %s, NULL)",
        [actor.id, user_id],
    )
    sessions_revoked, = cursor.fetchone()
```

## Integração, segurança e desempenho

- `AdminUserSummary` é um model Django `managed=False`. Com `PI4_DB_TARGET=local` e `PI4_ABD_ADMIN_USERS_VIEW=true`, o GET da listagem administrativa lê `v_admin_users` após a verificação de autenticação e perfil existente. A opção vem desligada e é ignorada na Neon. Os filtros, a ordenação, o limite de 500, os contadores e o JSON são os mesmos nos dois caminhos. O instante de referência de expiração é o início da consulta SQL, comum às linhas da lista. O detalhe e as operações de escrita continuam nos serviços atuais.
- Todas as views usam `security_invoker`. `SELECT` na view e `USAGE` no schema requerem também os grants necessários nas relações de origem. O ensaio verifica permissões ao nível da coluna, podendo consultar a projeção sem ler hashes ou nomes de pacientes. Um role com grant só na view recebe `42501`. O filtro por clínica e os controlos de perfil continuam na aplicação. [PostgreSQL 18 — CREATE VIEW](https://www.postgresql.org/docs/18/sql-createview.html)
- O procedimento usa `SECURITY INVOKER`, tabelas qualificadas e `search_path = pg_catalog, pi4, pg_temp`. A execução depende de `EXECUTE`, acesso de leitura e atualização para o lock do utilizador, `UPDATE` de `revoked_at`, `INSERT` nas colunas autorizadas da auditoria e `EXECUTE` no validador de `changed_fields`. Nenhum objeto ABD tem grant para `PUBLIC`. As ACLs só incidem sobre objetos novos. Não há revogação de `TEMPORARY`, `USAGE` ou `CREATE` global, nem grants ao runtime da release. [PostgreSQL 18 — CREATE PROCEDURE](https://www.postgresql.org/docs/18/sql-createprocedure.html) · [CALL](https://www.postgresql.org/docs/18/sql-call.html)
- As FKs e a unicidade existentes asseguram a cardinalidade dos joins. `auth_sessions_user_active_idx`, os índices de `(order_id, position)` e de `(work_id, position)` dão suporte a filtros por chave. A atualização de revogação usa a condição `revoked_at IS NULL` do índice parcial. Nos dados pequenos do ensaio, o planner pode preferir um scan sequencial. O dashboard conta tabelas completas. A listagem ordena e limita o resultado a 500, e o custo dos joins e da contagem lateral deve ser medido com cardinalidades representativas antes de adoção ampla. O ensaio usa `EXPLAIN (ANALYZE, BUFFERS)` em três `SELECT`, sem introduzir índices ou materialização.
- Duas chamadas concorrentes à revogação disputaram o lock do mesmo utilizador. A segunda aguardou a primeira e, após rollback da primeira, confirmou duas revogações e um só evento persistente. O conjunto separado de testes verifica rejeição de ator não administrador, alvo inexistente, ausência de `EXECUTE` e falta de permissão de escrita no audit log. O teste de auditoria confirma o bloqueio de `DELETE`.

| Ensaio | Resultado |
|---|---|
| PostgreSQL 18.4, propostas ABD | 6/6 cenários. O GET de 5 contas passou de 12 para 7 consultas SQL com o mesmo JSON. |
| `EXPLAIN (ANALYZE, BUFFERS)` | Numa execução sintética, administração 0,499 ms, etapas 0,103 ms e dashboard 0,186 ms. |
| Regressão Django | `manage.py check` sem alertas e 75/75 testes com SQLite em memória. |
| Regressão Sprint 3.5 | 8/8 cenários HTTP no PostgreSQL 18 isolado. |
| Migrador | 10/10 testes. |

## Demonstração académica

De `PI4-Django`, executar `.\.venv\Scripts\python.exe scripts/test-abd-postgres.py` num ambiente com PostgreSQL 18 local. Usa `POSTGRES_BIN` quando definido e cria um cluster descartável em loopback, popula apenas dados sintéticos e encerra o cluster no fim. Estes exemplos usam os dados do ensaio.

```sql
-- Consultar o contador por encomenda e confirmar a soma sem cruzar memberships.
SELECT sum(work_count) AS works FROM pi4.v_orders_summary;
SELECT * FROM pi4.v_dashboard_statistics;

-- Mostrar a ordem persistida das etapas e o plano da consulta de leitura.
EXPLAIN (ANALYZE, BUFFERS)
SELECT position, name_snapshot FROM pi4.v_work_stages
WHERE work_id = '00000000-0000-0000-0000-00000000001e'
ORDER BY position;

-- Usar apenas os UUIDs sintéticos num cluster de ensaio equipado com a auditoria.
BEGIN;
CALL pi4.revoke_user_sessions_audited(
  '00000000-0000-0000-0000-000000000001',
  '00000000-0000-0000-0000-000000000002',
  NULL
);
ROLLBACK;
```

Para demonstrar a configuração já instalada sem escrita, executar `queries/inventory_pi4_objects.sql` numa sessão de leitura em loopback. Os triggers internos ficam identificados na coluna `internal` e a coluna `definition` apresenta o SQL de cada objeto.

## Aprovação e aplicação

As propostas ABD ficam em `proposals/`, fora do migrador. A instalação desta sprint foi em PostgreSQL isolado. Antes de promover as views, aprovar as projeções e a respetiva matriz de grants. Antes de promover a revogação, aprovar a auditoria e o chamador, rever a matriz do runtime e resolver com a equipa o ordinal 005 que aparece tanto na proposta administrativa como na migration remota de encomendas. O SQL e os checksums da release, incluindo a 003 original e as regras de obrigatoriedade de médicos, continuam sob os gates existentes.
