-- Depois da 0019: as operações normais de uma clínica continuam funcionando. Rodar só em cópia local.
\set ON_ERROR_STOP on
begin;
insert into auth.users(id,email) values ('a0000000-0000-0000-0000-00000000000a','dona@teste.local');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"a0000000-0000-0000-0000-00000000000a","email":"dona@teste.local","role":"authenticated"}',true) \g /dev/null
insert into companies(name) values ('Clínica (teste)');
do $$
declare c uuid := my_company_id(); pac uuid; prof uuid; serv uuid; conv uuid; msg uuid; ag uuid; n int;
begin
  insert into customers(company_id,name,phone) values (c,'Paciente','5500000000001') returning id into pac;
  insert into profissionais(company_id,nome) values (c,'Profissional') returning id into prof;
  insert into servicos(company_id,nome,preco) values (c,'Consulta',100) returning id into serv;
  insert into agendamentos(company_id,customer_id,profissional_id,servico_id,inicio,fim) values (c,pac,prof,serv,now(),now()+interval '30 min') returning id into ag;
  update agendamentos set status='confirmado' where id=ag;
  insert into sales(company_id,customer_id,description,amount) values (c,pac,'Consulta',100);
  insert into sales(company_id,description,amount) values (c,'Sem paciente',10);
  insert into tasks(company_id,customer_id,title) values (c,pac,'Ligar');
  insert into conversations(company_id,customer_id,wa_id) values (c,pac,'5500000000001') returning id into conv;
  insert into messages(company_id,conversation_id,direction,author,body) values (c,conv,'out','owner','oi') returning id into msg;
  insert into approvals(company_id,agent_kind,title,conversation_id,customer_id,message_id) values (c,'support','Resposta',conv,pac,msg);
  -- excluir o paciente continua soltando os vínculos (on delete set null / cascade)
  delete from customers where id=pac;
  select count(*) into n from agendamentos where id=ag and customer_id is null;
  if n <> 1 then raise exception 'vínculo não foi solto'; end if;
  raise notice 'uso normal: 11 operações OK';
end $$;
rollback;
