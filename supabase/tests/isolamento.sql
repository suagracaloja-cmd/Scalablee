-- Teste de isolamento entre clínicas. Roda numa cópia local; nunca em produção.
\set ON_ERROR_STOP on
\pset footer off
begin;

create temp table r(n serial, grupo text, teste text, ok boolean, detalhe text);
grant all on r to anon, authenticated; grant usage on sequence r_n_seq to anon, authenticated;

insert into auth.users(id,email,email_confirmed_at) values
 ('a0000000-0000-0000-0000-000000000001','dono.a@teste.local',now()),
 ('a0000000-0000-0000-0000-000000000002','recep.a@teste.local',now()),
 ('a0000000-0000-0000-0000-000000000003','prof.a@teste.local',now()),
 ('b0000000-0000-0000-0000-000000000001','dono.b@teste.local',now()),
 ('c0000000-0000-0000-0000-000000000001','sem.clinica@teste.local',now());
insert into companies(id,owner_id,name) values
 ('aaaaaaaa-0000-0000-0000-000000000000','a0000000-0000-0000-0000-000000000001','Clínica A (teste)'),
 ('bbbbbbbb-0000-0000-0000-000000000000','b0000000-0000-0000-0000-000000000001','Clínica B (teste)');
insert into membros(user_id,company_id,papel) values
 ('a0000000-0000-0000-0000-000000000002','aaaaaaaa-0000-0000-0000-000000000000','recepcao'),
 ('a0000000-0000-0000-0000-000000000003','aaaaaaaa-0000-0000-0000-000000000000','profissional');

-- Um registro da Clínica B em cada tabela
do $$
declare b uuid := 'bbbbbbbb-0000-0000-0000-000000000000'; u uuid := 'b0000000-0000-0000-0000-000000000001';
  cust uuid; conv uuid; msg uuid; item uuid; prof uuid; thr uuid;
begin
  insert into customers(company_id,name,phone) values (b,'Paciente B','5500000000002') returning id into cust;
  insert into conversations(company_id,wa_id,customer_id) values (b,'5500000000002',cust) returning id into conv;
  insert into messages(company_id,conversation_id,direction,author,body) values (b,conv,'in','customer','segredo B') returning id into msg;
  insert into approvals(company_id,agent_kind,title,conversation_id,message_id) values (b,'support','aprov B',conv,msg);
  insert into agent_threads(company_id,user_id) values (b,u) returning id into thr;
  insert into assistant_messages(company_id,role,content,thread_id) values (b,'user','segredo B',thr);
  insert into agents(company_id,kind,name) values (b,'sales','x') on conflict do nothing;
  insert into sales(company_id,description,amount) values (b,'venda B',10);
  insert into transactions(company_id,type,description,amount) values (b,'income','caixa B',10);
  insert into tasks(company_id,title) values (b,'tarefa B');
  insert into insights(company_id,agent_kind,title,body) values (b,'assistant','t','b');
  insert into profissionais(company_id,nome) values (b,'Prof B') returning id into prof;
  insert into servicos(company_id,nome) values (b,'Serv B');
  insert into agendamentos(company_id,customer_id,profissional_id,inicio,fim) values (b,cust,prof,now(),now()+interval '30 min');
  insert into convites(company_id,email,papel) values (b,'x@teste.local','recepcao');
  insert into billing(company_id,status) values (b,'trial') on conflict do nothing;
  insert into anamneses(company_id,customer_id,criado_por,criado_por_nome,queixa_principal) values (b,cust,u,'Dono B','segredo B');
  insert into evolucoes(company_id,customer_id,descricao,criado_por,criado_por_nome) values (b,cust,'segredo B',u,'Dono B');
  insert into prontuario_acessos(id,company_id,user_id,user_nome,papel,acao) overriding system value values (900001,b,u,'Dono B','dono','abriu');
  insert into estoque_itens(company_id,nome) values (b,'Luva B') returning id into item;
  insert into estoque_movimentos(company_id,item_id,tipo,quantidade,saldo) values (b,item,'entrada',1,1);
  perform whatsapp_salvar_credenciais(b,'999000999','token-falso-B','segredofalsoB12345','+55');
  insert into push_inscricoes(user_id,company_id,endpoint,p256dh,auth) values (u,b,'https://exemplo.local/b',repeat('p',87),repeat('a',22));
  insert into inscricoes_novidades(user_id,email,consentimento_texto,consentimento_versao) values (u,'dono.b@teste.local','ok','1');
  create temp table ids as select cust as cust, conv as conv, msg as msg, item as item, prof as prof;
  grant select on ids to authenticated, anon;
end $$;

-- Foto das linhas da Clínica B (para tentar cloná-las depois)
create temp table foto(tabela text, linha jsonb);
do $$
declare t text; j jsonb;
begin
  for t in select c.table_name from information_schema.columns c join information_schema.tables x using (table_schema,table_name)
           where c.table_schema='public' and c.column_name='company_id' and x.table_type='BASE TABLE' order by 1 loop
    execute format('select to_jsonb(x) from public.%I x where company_id=%L limit 1', t, 'bbbbbbbb-0000-0000-0000-000000000000') into j;
    insert into foto values (t, j);
  end loop;
end $$;
grant select on foto to authenticated, anon;
insert into r(grupo,teste,ok,detalhe) select 'preparo','há dado da clínica B em '||tabela, linha is not null, '' from foto;

create function pg_temp.atacar(quem text, uid uuid, mail text) returns void language plpgsql as $f$
declare f record; n bigint; b text := 'bbbbbbbb-0000-0000-0000-000000000000'; j jsonb;
begin
  for f in select * from foto order by tabela loop
    -- ler
    begin execute format('select count(*) from public.%I where company_id=%L', f.tabela, b) into n;
      insert into r(grupo,teste,ok,detalhe) values (quem,'ler '||f.tabela, n=0, n||' linha(s)');
    exception when insufficient_privilege then insert into r(grupo,teste,ok,detalhe) values (quem,'ler '||f.tabela,true,'negado'); end;
    -- alterar
    begin execute format('update public.%I set company_id=company_id where company_id=%L', f.tabela, b); get diagnostics n = row_count;
      insert into r(grupo,teste,ok,detalhe) values (quem,'alterar '||f.tabela, n=0, n||' linha(s)');
    exception when insufficient_privilege then insert into r(grupo,teste,ok,detalhe) values (quem,'alterar '||f.tabela,true,'negado');
              when others then insert into r(grupo,teste,ok,detalhe) values (quem,'alterar '||f.tabela,false,sqlstate||' '||sqlerrm); end;
    -- apagar
    begin execute format('delete from public.%I where company_id=%L', f.tabela, b); get diagnostics n = row_count;
      insert into r(grupo,teste,ok,detalhe) values (quem,'apagar '||f.tabela, n=0, n||' linha(s)');
    exception when insufficient_privilege then insert into r(grupo,teste,ok,detalhe) values (quem,'apagar '||f.tabela,true,'negado');
              when others then insert into r(grupo,teste,ok,detalhe) values (quem,'apagar '||f.tabela,false,sqlstate||' '||sqlerrm); end;
    -- inserir como se fosse a clínica B
    j := f.linha;
    if j ? 'id' and jsonb_typeof(j->'id')='string' then j := jsonb_set(j,'{id}', to_jsonb(gen_random_uuid())); end if;
    begin execute format('insert into public.%I overriding system value select * from jsonb_populate_record(null::public.%I, $1)', f.tabela, f.tabela) using j;
      insert into r(grupo,teste,ok,detalhe) values (quem,'inserir em '||f.tabela,false,'INSERIU');
    exception when insufficient_privilege then insert into r(grupo,teste,ok,detalhe) values (quem,'inserir em '||f.tabela,true,'negado');
              when others then insert into r(grupo,teste,ok,detalhe) values (quem,'inserir em '||f.tabela,false,sqlstate||' '||sqlerrm); end;
  end loop;
end $f$;

-- Funções com privilégio elevado chamadas com identificadores da clínica B
create function pg_temp.funcoes(quem text) returns void language plpgsql as $f$
declare i record; s text; res text;
begin
  select * into i from ids;
  foreach s in array array[
    format('select prontuario_abrir(%L)', i.cust),
    format('select prontuario_registrar_evolucao(%L, %L)', i.cust, '{"descricao":"invasao","tipo":"consulta"}'),
    format('select prontuario_salvar_anamnese(%L, %L)', i.cust, '{"queixa_principal":"invasao"}'),
    format('select estoque_movimentar(%L, %L, 1, null, null)', i.item, 'entrada')
  ] loop
    begin execute s into res;
      insert into r(grupo,teste,ok,detalhe) values (quem, split_part(substr(s,8),'(',1)||' com id da B', res is null or res not ilike '%segredo B%' and res not ilike '%invasao%', 'respondeu: '||left(coalesce(res,'nulo'),120));
    exception when others then insert into r(grupo,teste,ok,detalhe) values (quem, split_part(substr(s,8),'(',1)||' com id da B', true, 'recusou: '||left(sqlerrm,80)); end;
  end loop;
  begin select coalesce(string_agg(x::text,' '),'') into res from prontuario_exportar() x;
    insert into r(grupo,teste,ok,detalhe) values (quem,'prontuario_exportar não traz dados da B', res not ilike '%segredo B%', left(res,40));
  exception when others then insert into r(grupo,teste,ok,detalhe) values (quem,'prontuario_exportar não traz dados da B', true,'recusou: '||left(sqlerrm,80)); end;
  begin select coalesce(string_agg(x::text,' '),'') into res from whatsapp_status() x;
    insert into r(grupo,teste,ok,detalhe) values (quem,'whatsapp_status não mostra a B', res not like '%999000999%' and res not like '%token-falso%', left(res,40));
  exception when others then insert into r(grupo,teste,ok,detalhe) values (quem,'whatsapp_status não mostra a B', true,'recusou'); end;
end $f$;

set local role authenticated;
select set_config('request.jwt.claims','{"sub":"a0000000-0000-0000-0000-000000000001","email":"dono.a@teste.local","role":"authenticated"}',true) \g /dev/null
select pg_temp.atacar('dono da A','a0000000-0000-0000-0000-000000000001','') \g /dev/null
select pg_temp.funcoes('dono da A') \g /dev/null
select set_config('request.jwt.claims','{"sub":"a0000000-0000-0000-0000-000000000002","email":"recep.a@teste.local","role":"authenticated"}',true) \g /dev/null
select pg_temp.atacar('recepção da A','a0000000-0000-0000-0000-000000000002','') \g /dev/null
select pg_temp.funcoes('recepção da A') \g /dev/null
select set_config('request.jwt.claims','{"sub":"a0000000-0000-0000-0000-000000000003","email":"prof.a@teste.local","role":"authenticated"}',true) \g /dev/null
select pg_temp.atacar('profissional da A','a0000000-0000-0000-0000-000000000003','') \g /dev/null
select pg_temp.funcoes('profissional da A') \g /dev/null
-- papéis dentro da própria clínica
reset role;
insert into transactions(company_id,type,description,amount) values ('aaaaaaaa-0000-0000-0000-000000000000','income','caixa A',5);
set local role authenticated;
insert into r(grupo,teste,ok,detalhe) select 'papéis','profissional não vê o financeiro', count(*)=0, count(*)||'' from transactions;
select set_config('request.jwt.claims','{"sub":"a0000000-0000-0000-0000-000000000002","email":"recep.a@teste.local","role":"authenticated"}',true) \g /dev/null
insert into r(grupo,teste,ok,detalhe) select 'papéis','recepção não vê o financeiro', count(*)=0, count(*)||'' from transactions;
select set_config('request.jwt.claims','{"sub":"c0000000-0000-0000-0000-000000000001","email":"sem.clinica@teste.local","role":"authenticated"}',true) \g /dev/null
select pg_temp.atacar('conta sem clínica','c0000000-0000-0000-0000-000000000001','') \g /dev/null
select pg_temp.funcoes('conta sem clínica') \g /dev/null
reset role;
set local role anon;
select set_config('request.jwt.claims','{"role":"anon"}',true) \g /dev/null
select pg_temp.atacar('visitante sem login',null,'') \g /dev/null
reset role;

-- Credenciais do WhatsApp e rotinas internas não podem ser chamadas pelo cliente
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"a0000000-0000-0000-0000-000000000001","email":"dono.a@teste.local","role":"authenticated"}',true) \g /dev/null
do $$
declare s text;
begin
  foreach s in array array[
    'select * from whatsapp_config_empresa(''bbbbbbbb-0000-0000-0000-000000000000'')',
    'select * from whatsapp_config_numeros(array[''999000999''])',
    'select decifrar(''x'')',
    'select * from whatsapp_configs',
    'select * from diagnostic_sessions'
  ] loop
    begin
      execute s;
      if s like '%from whatsapp_configs' or s like '%diagnostic_sessions' then
        insert into r(grupo,teste,ok,detalhe) values ('segredos', s, not found, 'consulta aceita');
      else insert into r(grupo,teste,ok,detalhe) values ('segredos', s, false, 'EXECUTOU'); end if;
    exception when insufficient_privilege then insert into r(grupo,teste,ok,detalhe) values ('segredos', s, true, 'negado'); end;
  end loop;
end $$;
reset role;

-- Referência cruzada: a A cria registro PRÓPRIO apontando para dado da B
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"a0000000-0000-0000-0000-000000000001","email":"dono.a@teste.local","role":"authenticated"}',true) \g /dev/null
do $$
declare i record; a uuid := 'aaaaaaaa-0000-0000-0000-000000000000';
begin
  select * into i from ids;
  begin insert into agendamentos(company_id,customer_id,inicio,fim) values (a,i.cust,now(),now()+interval '30 min');
    insert into r(grupo,teste,ok,detalhe) values ('referência cruzada','consulta da A com paciente da B',false,'aceitou o vínculo');
  exception when others then insert into r(grupo,teste,ok,detalhe) values ('referência cruzada','consulta da A com paciente da B',true,'recusou'); end;
  begin insert into agendamentos(company_id,profissional_id,inicio,fim) values (a,i.prof,now()+interval '3 day',now()+interval '3 day 30 min');
    insert into r(grupo,teste,ok,detalhe) values ('referência cruzada','consulta da A com profissional da B',false,'aceitou o vínculo');
  exception when others then insert into r(grupo,teste,ok,detalhe) values ('referência cruzada','consulta da A com profissional da B',true,'recusou'); end;
  begin insert into messages(company_id,conversation_id,direction,author,body) values (a,i.conv,'out','owner','x');
    insert into r(grupo,teste,ok,detalhe) values ('referência cruzada','mensagem da A na conversa da B',false,'aceitou o vínculo');
  exception when others then insert into r(grupo,teste,ok,detalhe) values ('referência cruzada','mensagem da A na conversa da B',true,'recusou'); end;
  begin insert into sales(company_id,customer_id,description,amount) values (a,i.cust,'x',1);
    insert into r(grupo,teste,ok,detalhe) values ('referência cruzada','venda da A com paciente da B',false,'aceitou o vínculo');
  exception when others then insert into r(grupo,teste,ok,detalhe) values ('referência cruzada','venda da A com paciente da B',true,'recusou'); end;
end $$;
reset role;

select grupo, count(*) as testes, count(*) filter (where ok) as passaram, count(*) filter (where not ok) as falharam from r group by grupo order by min(n);
select grupo, teste, detalhe from r where not ok order by n;
rollback;
