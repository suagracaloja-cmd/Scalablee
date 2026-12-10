-- Fluxo completo do Raio-X como visitante anônimo (rodar em cópia local).
\set ON_ERROR_STOP on
begin;
set local role anon;
do $$
declare t text; r jsonb; g jsonb; respostas jsonb := '{}'; k text; n int := 0;
begin
  t := diag_start('{"name":"Teste","clinic":"Clínica Teste","team":"2-3","email":"teste@exemplo.com","specialty":""}'::jsonb, true, false, 'v1') ->> 'token';
  if t is null then raise exception 'sem código'; end if;
  for k in select q from (values ('fin1'),('fin2'),('fin3'),('fin4'),('fin5'),('ate1'),('ate2'),('ate3'),('ate4'),('ate5'),('com1'),('com2'),('com3'),('com4'),('com5'),('ope1'),('ope2'),('ope3'),('ope4'),('ope5'),('ges1'),('ges2'),('ges3'),('ges4'),('ges5')) v(q) loop
    perform diag_save_answer(t, k, 3); respostas := respostas || jsonb_build_object(k, 3); n := n + 1;
  end loop;
  r := to_jsonb(diag_complete(t, respostas, '{"engineVersion":"teste"}'::jsonb, 'teste'));
  g := to_jsonb(diag_get(t));
  if g ->> 'status' <> 'completed' or g -> 'report' is null then raise exception 'não persistiu: %', g; end if;
  raise notice 'Raio-X: % respostas salvas, status %, nota %', n, g ->> 'status', r ->> 'overall100';
  perform diag_delete(t);
  if diag_get(t) is not null and diag_get(t)::text <> 'null' then raise exception 'não apagou'; end if;
  raise notice 'Raio-X: exclusão pelo próprio visitante OK';
end $$;
rollback;
