# Testes (somente em cópia local do banco, nunca na produção)
1. `stubs_supabase_local.sql` num Postgres vazio, depois as migrações em ordem.
2. `isolamento.sql`, `privilegios.sql`, `uso_normal.sql`, `raiox_fim_a_fim.sql` (este exige a migração do Raio-X).
3. `node --experimental-transform-types --test supabase/tests/aprovacao_whatsapp.test.ts`
