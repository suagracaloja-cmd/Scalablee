-- 0019 — Vínculos só dentro da mesma clínica.
-- As regras de acesso já impedem ler ou alterar dados de outra clínica. Esta migração fecha o que faltava:
-- um registro da própria clínica não pode apontar para paciente, conversa, mensagem, profissional ou serviço
-- de outra. Só acrescenta (nenhum dado é apagado nem alterado). Desfazer: supabase/rollback/0019_remover.sql

create or replace function public.exigir_mesma_clinica() returns trigger
language plpgsql security definer set search_path = '' as $$
declare
  i int := 0;
  v_ref uuid;
  v_ok boolean;
begin
  -- argumentos em pares: coluna, tabela referenciada
  while i < tg_nargs loop
    v_ref := nullif(to_jsonb(new) ->> tg_argv[i], '')::uuid;
    if v_ref is not null then
      execute format('select exists(select 1 from public.%I where id = $1 and company_id = $2)', tg_argv[i + 1])
        into v_ok using v_ref, new.company_id;
      if not v_ok then
        raise exception 'Registro vinculado não pertence a esta clínica.' using errcode = '42501';
      end if;
    end if;
    i := i + 2;
  end loop;
  return new;
end $$;
revoke execute on function public.exigir_mesma_clinica() from public, anon, authenticated;

drop trigger if exists mesma_clinica on public.sales;
create trigger mesma_clinica before insert or update of company_id, customer_id on public.sales
  for each row execute function public.exigir_mesma_clinica('customer_id', 'customers');

drop trigger if exists mesma_clinica on public.tasks;
create trigger mesma_clinica before insert or update of company_id, customer_id on public.tasks
  for each row execute function public.exigir_mesma_clinica('customer_id', 'customers');

drop trigger if exists mesma_clinica on public.conversations;
create trigger mesma_clinica before insert or update of company_id, customer_id on public.conversations
  for each row execute function public.exigir_mesma_clinica('customer_id', 'customers');

drop trigger if exists mesma_clinica on public.messages;
create trigger mesma_clinica before insert or update of company_id, conversation_id on public.messages
  for each row execute function public.exigir_mesma_clinica('conversation_id', 'conversations');

drop trigger if exists mesma_clinica on public.approvals;
create trigger mesma_clinica before insert or update of company_id, conversation_id, customer_id, message_id, thread_id on public.approvals
  for each row execute function public.exigir_mesma_clinica(
    'conversation_id', 'conversations', 'customer_id', 'customers', 'message_id', 'messages', 'thread_id', 'agent_threads');

drop trigger if exists mesma_clinica on public.agendamentos;
create trigger mesma_clinica before insert or update of company_id, customer_id, profissional_id, servico_id on public.agendamentos
  for each row execute function public.exigir_mesma_clinica(
    'customer_id', 'customers', 'profissional_id', 'profissionais', 'servico_id', 'servicos');
