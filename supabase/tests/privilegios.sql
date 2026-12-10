-- Tentativas de ganhar acesso ou privilégios (rodar em cópia local, com as migrações aplicadas).
\set ON_ERROR_STOP on
begin;
insert into auth.users(id,email) values ('a0000000-0000-0000-0000-00000000000a','a@t.local'),('b0000000-0000-0000-0000-00000000000b','b@t.local'),('c0000000-0000-0000-0000-00000000000c','recep.a@t.local');
insert into companies(id,name,owner_id) values ('aaaaaaaa-0000-0000-0000-000000000000','A','a0000000-0000-0000-0000-00000000000a'),('bbbbbbbb-0000-0000-0000-000000000000','B','b0000000-0000-0000-0000-00000000000b');
insert into membros(company_id,user_id,email,papel) values ('aaaaaaaa-0000-0000-0000-000000000000','c0000000-0000-0000-0000-00000000000c','recep.a@t.local','recepcao');
create temp table r(teste text, passou boolean) on commit drop; grant all on r to authenticated;
create function pg_temp.tenta(nome text, cmd text) returns void language plpgsql as $f$
declare n int; begin
  begin execute cmd; get diagnostics n = row_count; insert into r values (nome, n = 0);
  exception when others then insert into r values (nome, true); end;
end $f$;
grant execute on function pg_temp.tenta(text,text) to authenticated;
set local role authenticated;
do $$ begin perform set_config('request.jwt.claims','{"sub":"c0000000-0000-0000-0000-00000000000c","email":"recep.a@t.local","role":"authenticated"}',true); end $$;
select pg_temp.tenta('recepção da A entra como membro da B', $q$insert into membros(company_id,user_id,email,papel) values ('bbbbbbbb-0000-0000-0000-000000000000','c0000000-0000-0000-0000-00000000000c','recep.a@t.local','dono')$q$);
select pg_temp.tenta('recepção da A muda o próprio vínculo para a B', $q$update membros set company_id='bbbbbbbb-0000-0000-0000-000000000000' where user_id='c0000000-0000-0000-0000-00000000000c'$q$);
select pg_temp.tenta('recepção da A vira dona', $q$update membros set papel='dono' where user_id='c0000000-0000-0000-0000-00000000000c'$q$);
select pg_temp.tenta('recepção da A toma a posse da clínica A', $q$update companies set owner_id='c0000000-0000-0000-0000-00000000000c' where id='aaaaaaaa-0000-0000-0000-000000000000'$q$);
select pg_temp.tenta('recepção da A se marca como isenta de cobrança', $q$update billing set isento=true$q$);
do $$ begin perform set_config('request.jwt.claims','{"sub":"a0000000-0000-0000-0000-00000000000a","email":"a@t.local","role":"authenticated"}',true); end $$;
select pg_temp.tenta('dono da A se marca como isento de cobrança', $q$update billing set isento=true$q$);
select pg_temp.tenta('dono da A entra como membro da B', $q$insert into membros(company_id,user_id,email,papel) values ('bbbbbbbb-0000-0000-0000-000000000000','a0000000-0000-0000-0000-00000000000a','a@t.local','dono')$q$);
select teste, case when passou then 'bloqueado' else 'PERMITIU' end as resultado from r;
rollback;
