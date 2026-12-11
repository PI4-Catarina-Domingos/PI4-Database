# Privilégios residuais de `pi4_runtime_development`

Estado: aplicada em Neon development após validação do preflight e da allowlist efetiva. O SQL foi também validado em PostgreSQL isolado.
Uma consulta de leitura em Neon development confirmou `CONNECT`, `TEMPORARY` e
`USAGE` por `PUBLIC`, sem `CREATE` na base ou nos schemas `pi4` e `public`.

Em 02/12/2026 foi aceite, para development, a presença residual de `TEMPORARY` e
`USAGE` por `PUBLIC`, dentro dos controlos abaixo. As verificações do SQL confirmaram
estes limites antes de ativar o role.

## Limite técnico

PostgreSQL não possui um privilégio negativo (`DENY`). Um `REVOKE` aplicado apenas a
`pi4_runtime_development` remove grants diretos, mas não anula privilégios concedidos a
`PUBLIC`. Por isso, a proposta não revoga privilégios de `PUBLIC` nem de outros roles.

Num cluster PostgreSQL 18 inicializado com os defaults, permanecem efetivos:

- `CONNECT`, concedido explicitamente ao runtime e também normalmente disponível a
  `PUBLIC`;
- `TEMPORARY`, herdado de `PUBLIC`, embora não exista grant direto ao runtime;
- `USAGE` no schema `public`, herdado de `PUBLIC`; o `search_path` do runtime exclui esse
  schema (`pg_catalog, pi4`);
- `EXECUTE`, herdado de `PUBLIC`, nas funções antigas que devolvem `trigger`. Essas
  rotinas não são `SECURITY DEFINER` e o PostgreSQL não permite chamá-las diretamente
  como funções normais. O validador imutável de `changed_fields` recebe o único grant
  direto de `EXECUTE`, porque o CHECK do audit log precisa dele durante `INSERT`.

`CREATE` na base, no schema `pi4` ou no schema `public` continua proibido. Se a Neon
conceder `CREATE` a `PUBLIC`, o script aborta e reverte a criação do role; não tenta
corrigir globalmente esse estado.

## Risco efetivo

- `TEMPORARY` permite criar objetos temporários por sessão e consumir recursos até aos
  limites do serviço. Não permite criar objetos persistentes nos schemas da aplicação.
- `USAGE` em `public` permite referenciar objetos para os quais exista também privilégio
  de objeto. A exclusão de `public` do `search_path` reduz resolução acidental, mas não é
  um mecanismo de negação.
- O `EXECUTE` residual nas funções de trigger atuais não oferece uma chamada útil direta;
  uma futura rotina comum ou `SECURITY DEFINER` concedida a `PUBLIC` faria o preflight
  falhar e exigiria revisão.

Os controlos restantes mantêm-se estritos: sem ownership, privilégios recebidos de outros roles, atributos
privilegiados, DDL, sequências, GRANT OPTION, mutação do ledger de migrations, mutação do
audit log ou DML fora da allowlist exata de tabelas e colunas.

### Criação por um owner sem SUPERUSER

O PostgreSQL 18 concede automaticamente ao criador com `CREATEROLE` o direito de
administrar o role recém-criado. O script deixa `createrole_self_grant` vazio durante
a criação e só aceita essa associação no sentido criador → runtime, com
`ADMIN=true`, `SET=false`, `INHERIT=false` e grantor superutilizador. O runtime
continua sem pertencer a outros roles. O criador continua responsável pela
administração da credencial. [Documentação PostgreSQL 18](https://www.postgresql.org/docs/18/role-attributes.html)

## Alternativas que exigem autorização adicional

1. Revogar `TEMPORARY` a `PUBLIC` na base partilhada e reatribuir explicitamente aos
   roles que dele necessitem.
2. Revogar `USAGE`/`EXECUTE` a `PUBLIC` e criar grants nominativos para toda a equipa.
3. Criar uma base dedicada à aplicação com ACLs de `PUBLIC` endurecidas desde o início.
4. Manter a base partilhada e aceitar formalmente os privilégios residuais acima,
   acompanhados pelos checks efetivos do script.

As alternativas 1–3 alteram o ambiente de outros utilizadores e não estão autorizadas
nesta fase.
