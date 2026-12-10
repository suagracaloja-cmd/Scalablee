-- Desfaz a migração 0019 (não mexe em dados).
drop trigger if exists mesma_clinica on public.sales;
drop trigger if exists mesma_clinica on public.tasks;
drop trigger if exists mesma_clinica on public.conversations;
drop trigger if exists mesma_clinica on public.messages;
drop trigger if exists mesma_clinica on public.approvals;
drop trigger if exists mesma_clinica on public.agendamentos;
drop function if exists public.exigir_mesma_clinica();
