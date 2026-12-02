# Proposta de correção da sequência de migrations

Estado confirmado em 2026-12-01:

- Local `pi4_dev`: `001_order_capture.sql`, `002_auth_sessions.sql`, `003_doctors.sql`.
- Neon development `br-icy-hall-bjuudymk`: `001_order_capture.sql`, `002_auth_sessions.sql`.
- `003_clinics_profile.sql` e `004_order_optional_works.sql` não constam de nenhum dos dois ledgers.

## Problema

O migrador ordena nomes completos. Com dois ficheiros `003_*`, a ordem lexical coloca
`003_clinics_profile.sql` antes de `003_doctors.sql`. O histórico local contém
`003_doctors.sql` como terceiro registo e é, por isso, corretamente recusado como
incompatível. Aplicar a pasta atual à Neon também criaria uma ordem diferente da local.

## Sequência proposta

1. Manter `003_doctors.sql` inalterado.
2. Renomear, sem alterar conteúdo, o nunca aplicado `003_clinics_profile.sql` para
   `006_clinics_profile.sql`.
3. Renomear, sem alterar conteúdo, o nunca aplicado `004_order_optional_works.sql` para
   `007_order_optional_works.sql`.
4. Criar `004_doctors_status.sql` a partir do SQL proposto neste diretório.
5. Criar `005_admin_audit.sql` a partir do SQL proposto neste diretório.
6. Adicionar ao migrador validação de ordinal único e uma opção `--to`/`MIGRATION_TARGET`
   para aplicar primeiro até `004_doctors_status.sql` e, após validação, até
   `005_admin_audit.sql`.
7. Manter aliases de ledger apenas para as migrations renumeradas:
   `003_clinics_profile.sql` → `006_clinics_profile.sql` e
   `004_order_optional_works.sql` → `007_order_optional_works.sql`. O alias só é aceite
   se o SHA-256 do conteúdo coincidir; o ledger existente não é reescrito.
8. Recusar qualquer outro nome histórico, checksum divergente, alias duplicado ou ordinal
   repetido. Antes de cada execução Neon, confirmar no servidor `neondb` e
   `neon.branch_id=br-icy-hall-bjuudymk`.

Assim, local e Neon convergem para `001`, `002`, `003_doctors`, `004_doctors_status`,
`005_admin_audit` sem aplicar implicitamente alterações de clínicas ou encomendas. Os ficheiros 006/007
permanecem pendentes das respetivas decisões.

## Impacto

- Duas colunas booleanas `active`, ambas `NOT NULL DEFAULT true`.
- Um índice de pesquisa de médicos ativos.
- Um índice único normalizado para número de licença.
- Nenhuma alteração a encomendas, pacientes, utilizadores ou dados existentes.
- O preflight deve recusar a migration se existirem licenças duplicadas normalizadas.
- Ambientes com os nomes antigos 003/004 permanecem reconhecíveis pelos aliases e
  checksums. Ambientes desconhecidos exigem preflight read-only do ledger antes de
  qualquer aplicação; não se presume compatibilidade sem esse resultado.

## Divergência dos campos obrigatórios de médicos

`migrations/003_doctors.sql` já foi aplicada localmente e permanece byte a byte intacta.
O estado implementado e o contrato arquitetural não dizem hoje a mesma coisa:

| Campo | Migration 003 | Contrato arquitetural | Estado desta proposta |
|---|---|---|---|
| `name` | obrigatório | obrigatório | alinhado |
| `email` | `NOT NULL` | opcional (`email?`) | divergência aberta |
| `phone` | `NOT NULL` | opcional (`phone?`) | divergência aberta |
| `license_number` | `NOT NULL` | não consta do agregado Doctor | decisão de domínio pendente |
| `specialty` | `NOT NULL` | não consta do agregado Doctor | decisão de domínio pendente |

Referências do contrato: `PI4-Web/planning/architecture/DOMAIN-MODEL.md` (Doctor) e
`PI4-Web/planning/architecture/API-CONTRACT.md` (`POST /doctors`). A API administrativa
atual exige os quatro campos porque tem de respeitar o schema efetivamente instalado;
isso não transforma a divergência numa decisão arquitetural.

Nenhuma proposta 004/005 altera nullability nem remove colunas. Qualquer convergência
exigirá decisão explícita e uma migration nova, posterior e append-only; nunca uma edição
retroativa da 003. A aplicação a Neon continua bloqueada até essa revisão estrutural e à
aprovação da sequência completa.

Esta proposta não foi aplicada. Renomear ficheiros e executar DDL exige aprovação da equipa.
