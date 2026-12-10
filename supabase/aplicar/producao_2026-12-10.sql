-- SCALABLE: atualização do banco de produção (projeto Scalablee), 10/12/2026.
-- Rodar UMA vez no SQL Editor do Supabase: colar tudo e tocar em Run.
-- Só acrescenta estruturas. Não apaga nem altera dados existentes.
-- São 4 blocos independentes; se um falhar, os anteriores continuam aplicados.
-- No fim aparece uma tabela de conferência: todas as linhas devem mostrar "ok".

-- ============ 1/4  Raio-X (diagnóstico gratuito) ============
begin;
-- Raio-X da Gestão da Clínica: diagnóstico gratuito, sem conta.
--
-- Modelo de segurança
--   * As quatro tabelas têm RLS ligada e NENHUMA política: anon e authenticated não leem nem escrevem nada direto.
--   * Todo acesso anônimo passa por funções SECURITY DEFINER (diag_*), que localizam a sessão por um token secreto.
--   * O token é gerado aqui, no banco, devolvido uma única vez e guardado só como hash (sha256).
--     Quem não tem o token não consegue ler, alterar nem apagar a sessão de ninguém, e as funções
--     respondem do mesmo jeito a um token inexistente e a um token de outra pessoa.
--   * A pontuação é recalculada aqui a partir das respostas, para que as métricas não dependam do navegador.
--   * Métricas e limpeza só existem para service_role.
--
-- Esta migração é aditiva: não altera nenhuma tabela nem função do produto existente.

create table public.diagnostic_sessions (
  id uuid primary key default gen_random_uuid(),
  token_hash bytea not null unique,
  status text not null default 'in_progress' check (status in ('in_progress', 'completed')),
  contact_name text not null check (char_length(contact_name) between 1 and 120),
  clinic_name text not null check (char_length(clinic_name) between 1 and 160),
  specialty text not null default '' check (char_length(specialty) <= 160),
  team_size text not null check (team_size in ('solo', '2-3', '4-7', '8-15', '16+')),
  email text not null check (char_length(email) between 5 and 254 and email ~* '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'),
  consent_at timestamptz not null default now(),
  consent_version text not null check (char_length(consent_version) between 1 and 20),
  marketing_consent boolean not null default false,
  last_question integer not null default 0 check (last_question between 0 and 25),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  completed_at timestamptz
);
create index diagnostic_sessions_created_idx on public.diagnostic_sessions (created_at);
create index diagnostic_sessions_status_idx on public.diagnostic_sessions (status, last_question);
create index diagnostic_sessions_email_idx on public.diagnostic_sessions (lower(email), created_at);

create table public.diagnostic_answers (
  session_id uuid not null references public.diagnostic_sessions (id) on delete cascade,
  question_key text not null check (question_key ~ '^(fin|ate|com|ope|ges)[1-5]$'),
  dimension text not null check (dimension in ('financeiro', 'atendimento', 'comercial', 'operacao', 'gestao')),
  -- 0 a 3; nulo = "Não sei / Não tenho essa informação" (lacuna de informação, nunca zero).
  value smallint check (value between 0 and 3),
  is_unknown boolean generated always as (value is null) stored,
  answered_at timestamptz not null default now(),
  primary key (session_id, question_key)
);
create index diagnostic_answers_question_idx on public.diagnostic_answers (question_key, value);

create table public.diagnostic_results (
  session_id uuid primary key references public.diagnostic_sessions (id) on delete cascade,
  overall_score smallint check (overall_score between 0 and 100),
  raw_total smallint check (raw_total between 0 and 75),
  valid_count smallint not null check (valid_count between 0 and 25),
  unknown_count smallint not null check (unknown_count between 0 and 25),
  unknown_pct smallint not null check (unknown_pct between 0 and 100),
  known_pct smallint not null check (known_pct between 0 and 100),
  band text check (band in ('critical', 'attention', 'developing', 'established')),
  dimension_scores jsonb not null,
  priorities text[] not null default '{}',
  report jsonb not null check (octet_length(report::text) <= 200000),
  engine_version text not null check (char_length(engine_version) between 1 and 20),
  generated_at timestamptz not null default now()
);
create index diagnostic_results_band_idx on public.diagnostic_results (band, overall_score);

create table public.diagnostic_events (
  id bigint generated always as identity primary key,
  session_id uuid not null references public.diagnostic_sessions (id) on delete cascade,
  event text not null check (event in ('started', 'completed', 'report_viewed', 'cta_clicked', 'pdf_downloaded', 'retake_started', 'signup_started')),
  props jsonb not null default '{}' check (octet_length(props::text) <= 500),
  created_at timestamptz not null default now()
);
create index diagnostic_events_event_idx on public.diagnostic_events (event, created_at);
create index diagnostic_events_session_idx on public.diagnostic_events (session_id);

-- RLS ligada e sem políticas: nada é acessível direto. Os privilégios padrão do Supabase
-- concedem tudo a anon/authenticated em tabelas novas, então são revogados explicitamente.
alter table public.diagnostic_sessions enable row level security;
alter table public.diagnostic_answers enable row level security;
alter table public.diagnostic_results enable row level security;
alter table public.diagnostic_events enable row level security;
revoke all on table public.diagnostic_sessions, public.diagnostic_answers, public.diagnostic_results, public.diagnostic_events from public, anon, authenticated;
revoke all on sequence public.diagnostic_events_id_seq from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Auxiliares internos (não são concedidos a anon nem a authenticated)
-- ---------------------------------------------------------------------------

create function public.diag_question_index(p_key text) returns integer
language sql immutable as $$
  select case when p_key ~ '^(fin|ate|com|ope|ges)[1-5]$'
    then (array_position(array['fin', 'ate', 'com', 'ope', 'ges'], substr(p_key, 1, 3)) - 1) * 5 + substr(p_key, 4, 1)::int
  end
$$;

create function public.diag_question_dimension(p_key text) returns text
language sql immutable as $$
  select case substr(p_key, 1, 3)
    when 'fin' then 'financeiro' when 'ate' then 'atendimento' when 'com' then 'comercial'
    when 'ope' then 'operacao' when 'ges' then 'gestao' end
$$;

-- Faixas: dimensão (escala 0–15) por parte inteira; geral (escala 0–100) por nota inteira. Mesmos cortes do front-end.
create function public.diag_band15(p_score numeric) returns text
language sql immutable as $$
  select case when p_score is null then null
    when floor(p_score) <= 4 then 'critical' when floor(p_score) <= 8 then 'attention'
    when floor(p_score) <= 12 then 'developing' else 'established' end
$$;

create function public.diag_band100(p_score integer) returns text
language sql immutable as $$
  select case when p_score is null then null
    when p_score <= 33 then 'critical' when p_score <= 59 then 'attention'
    when p_score <= 86 then 'developing' else 'established' end
$$;

create function public.diag_session_id(p_token text) returns uuid
language sql stable security definer set search_path = public as $$
  select id from public.diagnostic_sessions
  where token_hash = sha256(convert_to(coalesce(p_token, ''), 'UTF8')) and char_length(coalesce(p_token, '')) between 32 and 128
$$;

-- Pontuação a partir das 25 respostas (jsonb: chave -> 0..3 ou null). Espelha src/diagnostic/engine/score.ts.
create function public.diag_score(p_answers jsonb) returns jsonb
language plpgsql immutable as $$
declare
  d text;
  k text;
  v jsonb;
  dims jsonb := '{}';
  raw_d int; valid_d int; unknown_d int; s15 numeric;
  raw_t int := 0; valid_t int := 0; unknown_t int := 0;
  overall int;
begin
  foreach d in array array['financeiro', 'atendimento', 'comercial', 'operacao', 'gestao'] loop
    raw_d := 0; valid_d := 0; unknown_d := 0;
    for k, v in select key, value from jsonb_each(p_answers) loop
      if public.diag_question_dimension(k) = d then
        if jsonb_typeof(v) = 'null' then unknown_d := unknown_d + 1;
        else raw_d := raw_d + (v #>> '{}')::int; valid_d := valid_d + 1;
        end if;
      end if;
    end loop;
    s15 := case when valid_d = 0 then null else round((raw_d * 15)::numeric / (3 * valid_d), 1) end;
    dims := dims || jsonb_build_object(d, jsonb_build_object(
      'raw', raw_d, 'valid', valid_d, 'unknown', unknown_d, 'score15', s15, 'band', public.diag_band15(s15)));
    raw_t := raw_t + raw_d; valid_t := valid_t + valid_d; unknown_t := unknown_t + unknown_d;
  end loop;
  overall := case when valid_t = 0 then null else round((raw_t * 100)::numeric / (3 * valid_t))::int end;
  return jsonb_build_object(
    'dims', dims, 'overall100', overall,
    'raw_total', case when unknown_t = 0 and valid_t = 25 then raw_t end,
    'valid', valid_t, 'unknown', unknown_t,
    'unknown_pct', round(unknown_t * 100.0 / 25)::int, 'known_pct', round(valid_t * 100.0 / 25)::int,
    'band', public.diag_band100(overall));
end $$;

-- ---------------------------------------------------------------------------
-- API pública (anon e authenticated). Erros usam mensagens estáveis, como 'consent_required'.
-- ---------------------------------------------------------------------------

-- Cria a sessão e devolve o token secreto, uma única vez.
create function public.diag_start(p_profile jsonb, p_consent boolean, p_marketing boolean default false, p_consent_version text default 'v1')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_name text := btrim(coalesce(p_profile ->> 'name', ''));
  v_clinic text := btrim(coalesce(p_profile ->> 'clinic', ''));
  v_specialty text := btrim(coalesce(p_profile ->> 'specialty', ''));
  v_team text := coalesce(p_profile ->> 'team', '');
  v_email text := lower(btrim(coalesce(p_profile ->> 'email', '')));
  v_token text;
  v_id uuid;
  -- Proteção contra abuso: limites por hora, por e-mail e no total.
  max_per_email constant int := 10;
  max_total constant int := 3000;
begin
  if p_consent is distinct from true then raise exception 'consent_required' using errcode = 'P0001'; end if;
  if char_length(v_name) not between 1 and 120 or char_length(v_clinic) not between 1 and 160
     or char_length(v_specialty) > 160 or v_team not in ('solo', '2-3', '4-7', '8-15', '16+')
     or char_length(v_email) not between 5 and 254 or v_email !~* '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$'
     or char_length(coalesce(p_consent_version, '')) not between 1 and 20 then
    raise exception 'invalid_profile' using errcode = 'P0001';
  end if;
  if (select count(*) from public.diagnostic_sessions where lower(email) = v_email and created_at > now() - interval '1 hour') >= max_per_email
     or (select count(*) from public.diagnostic_sessions where created_at > now() - interval '1 hour') >= max_total then
    raise exception 'rate_limited' using errcode = 'P0001';
  end if;

  v_token := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
  insert into public.diagnostic_sessions (token_hash, contact_name, clinic_name, specialty, team_size, email, consent_version, marketing_consent)
  values (sha256(convert_to(v_token, 'UTF8')), v_name, v_clinic, v_specialty, v_team, v_email, p_consent_version, coalesce(p_marketing, false))
  returning id into v_id;
  insert into public.diagnostic_events (session_id, event) values (v_id, 'started');
  return jsonb_build_object('token', v_token);
end $$;

-- Salva uma resposta (salvamento automático). p_value nulo = "Não sei".
create function public.diag_save_answer(p_token text, p_question text, p_value integer)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := public.diag_session_id(p_token);
  v_status text;
begin
  if v_id is null then raise exception 'invalid_session' using errcode = 'P0001'; end if;
  select status into v_status from public.diagnostic_sessions where id = v_id;
  if v_status <> 'in_progress' then raise exception 'already_completed' using errcode = 'P0001'; end if;
  if public.diag_question_index(p_question) is null or (p_value is not null and p_value not between 0 and 3) then
    raise exception 'invalid_answer' using errcode = 'P0001';
  end if;
  insert into public.diagnostic_answers (session_id, question_key, dimension, value)
  values (v_id, p_question, public.diag_question_dimension(p_question), p_value)
  on conflict (session_id, question_key) do update set value = excluded.value, answered_at = now();
  update public.diagnostic_sessions
  set last_question = greatest(last_question, public.diag_question_index(p_question)), updated_at = now()
  where id = v_id;
  return true;
end $$;

-- Recupera a sessão para retomar o questionário ou rever o relatório. Token inválido devolve nulo.
create function public.diag_get(p_token text)
returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare
  v_id uuid := public.diag_session_id(p_token);
begin
  if v_id is null then return null; end if;
  return (
    select jsonb_build_object(
      'status', s.status,
      'profile', jsonb_build_object('name', s.contact_name, 'clinic', s.clinic_name, 'specialty', s.specialty, 'team', s.team_size, 'email', s.email),
      'answers', coalesce((select jsonb_object_agg(a.question_key, a.value) from public.diagnostic_answers a where a.session_id = s.id), '{}'::jsonb),
      'last_question', s.last_question,
      'created_at', s.created_at,
      'completed_at', s.completed_at,
      'report', (select r.report from public.diagnostic_results r where r.session_id = s.id))
    from public.diagnostic_sessions s where s.id = v_id);
end $$;

-- Conclui: valida as 25 respostas, grava, calcula a pontuação e guarda o relatório. Repetir é seguro.
create function public.diag_complete(p_token text, p_answers jsonb, p_report jsonb, p_engine_version text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := public.diag_session_id(p_token);
  v_status text;
  k text;
  v jsonb;
  v_scores jsonb;
  v_priorities text[];
  n int := 0;
begin
  if v_id is null then raise exception 'invalid_session' using errcode = 'P0001'; end if;
  select status into v_status from public.diagnostic_sessions where id = v_id;
  if v_status = 'completed' then
    return (select jsonb_build_object('overall100', overall_score, 'band', band) from public.diagnostic_results where session_id = v_id);
  end if;

  if p_answers is null or jsonb_typeof(p_answers) <> 'object' or p_report is null or jsonb_typeof(p_report) <> 'object'
     or char_length(coalesce(p_engine_version, '')) not between 1 and 20 then
    raise exception 'invalid_payload' using errcode = 'P0001';
  end if;
  for k, v in select key, value from jsonb_each(p_answers) loop
    n := n + 1;
    if public.diag_question_index(k) is null
       or not (jsonb_typeof(v) = 'null' or (jsonb_typeof(v) = 'number' and (v #>> '{}') in ('0', '1', '2', '3'))) then
      raise exception 'invalid_answer' using errcode = 'P0001';
    end if;
  end loop;
  if n <> 25 then raise exception 'incomplete_answers' using errcode = 'P0001'; end if;
  if octet_length(p_report::text) > 200000 then raise exception 'invalid_payload' using errcode = 'P0001'; end if;

  insert into public.diagnostic_answers (session_id, question_key, dimension, value)
  select v_id, key, public.diag_question_dimension(key), case when jsonb_typeof(value) = 'null' then null else (value #>> '{}')::smallint end
  from jsonb_each(p_answers)
  on conflict (session_id, question_key) do update set value = excluded.value, answered_at = now();

  v_scores := public.diag_score(p_answers);
  select coalesce(array_agg(x.dim), '{}') into v_priorities
  from (select e ->> 'dim' as dim from jsonb_array_elements(case when jsonb_typeof(p_report -> 'priorities') = 'array' then p_report -> 'priorities' else '[]'::jsonb end) e) x
  where x.dim in ('financeiro', 'atendimento', 'comercial', 'operacao', 'gestao');

  insert into public.diagnostic_results (session_id, overall_score, raw_total, valid_count, unknown_count, unknown_pct, known_pct, band, dimension_scores, priorities, report, engine_version)
  values (v_id, (v_scores ->> 'overall100')::int, (v_scores ->> 'raw_total')::int, (v_scores ->> 'valid')::int, (v_scores ->> 'unknown')::int,
          (v_scores ->> 'unknown_pct')::int, (v_scores ->> 'known_pct')::int, v_scores ->> 'band', v_scores -> 'dims', v_priorities, p_report, p_engine_version);
  update public.diagnostic_sessions set status = 'completed', completed_at = now(), updated_at = now(), last_question = 25 where id = v_id;
  insert into public.diagnostic_events (session_id, event) values (v_id, 'completed');
  return jsonb_build_object('overall100', v_scores -> 'overall100', 'band', v_scores -> 'band');
end $$;

-- Registra um evento da jornada. Só aceita eventos disparados pelo navegador; 'started' e 'completed' são do servidor.
create function public.diag_track(p_token text, p_event text, p_props jsonb default '{}')
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := public.diag_session_id(p_token);
begin
  if v_id is null or p_event not in ('report_viewed', 'cta_clicked', 'pdf_downloaded', 'retake_started', 'signup_started') then return false; end if;
  if (select count(*) from public.diagnostic_events where session_id = v_id) >= 200 then return false; end if;
  -- Só guarda o local do clique; nenhum outro dado do navegador é aceito.
  insert into public.diagnostic_events (session_id, event, props)
  values (v_id, p_event, jsonb_build_object('placement', left(coalesce(p_props ->> 'placement', ''), 40)));
  return true;
end $$;

-- Direito de exclusão (LGPD): apaga a sessão e tudo que depende dela.
create function public.diag_delete(p_token text)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_id uuid := public.diag_session_id(p_token);
begin
  if v_id is null then return false; end if;
  delete from public.diagnostic_sessions where id = v_id;
  return true;
end $$;

-- ---------------------------------------------------------------------------
-- Operação interna (só service_role): métricas da jornada e limpeza por prazo de retenção.
-- ---------------------------------------------------------------------------

create function public.diagnostic_metrics()
returns jsonb
language sql stable security definer set search_path = public as $$
  with s as (select count(*) as started, count(*) filter (where status = 'completed') as completed from public.diagnostic_sessions),
  ev as (
    select event, count(distinct session_id) as sessions from public.diagnostic_events
    where event in ('report_viewed', 'cta_clicked', 'pdf_downloaded', 'retake_started', 'signup_started') group by event),
  done as (select count(*) as n from public.diagnostic_results)
  select jsonb_build_object(
    'started', (select started from s),
    'completed', (select completed from s),
    'completion_rate', (select case when started = 0 then null else round(completed * 100.0 / started, 1) end from s),
    -- Onde quem não concluiu parou: última pergunta respondida (0 = nenhuma).
    'abandonment_by_last_question', coalesce((
      select jsonb_agg(jsonb_build_object('last_question', last_question, 'sessions', c) order by last_question)
      from (select last_question, count(*) as c from public.diagnostic_sessions where status = 'in_progress' group by last_question) t), '[]'::jsonb),
    'score_distribution', coalesce((
      select jsonb_agg(jsonb_build_object('range', b, 'sessions', c) order by b)
      from (select case when overall_score is null then 'sem nota' when overall_score < 20 then '00-19' when overall_score < 40 then '20-39'
                        when overall_score < 60 then '40-59' when overall_score < 80 then '60-79' else '80-100' end as b, count(*) as c
            from public.diagnostic_results group by 1) t), '[]'::jsonb),
    'overall_bands', coalesce((select jsonb_object_agg(coalesce(band, 'sem nota'), c) from (select band, count(*) as c from public.diagnostic_results group by band) t), '{}'::jsonb),
    'dimension_bands', coalesce((
      select jsonb_object_agg(dimension, bands) from (
        select dimension, jsonb_object_agg(coalesce(band, 'sem nota'), c) as bands
        from (select d.key as dimension, d.value ->> 'band' as band, count(*) as c
              from public.diagnostic_results r, jsonb_each(r.dimension_scores) d group by 1, 2) q group by dimension) t), '{}'::jsonb),
    -- Problemas mais frequentes: % de respostas fracas (0 ou 1) e % de "não sei", por pergunta, entre diagnósticos concluídos.
    'frequent_problems', coalesce((
      select jsonb_agg(jsonb_build_object('question', question_key, 'weak_pct', weak_pct, 'unknown_pct', unknown_pct, 'answers', total) order by weak_pct desc, question_key)
      from (select a.question_key, count(*) as total,
                   round(count(*) filter (where a.value in (0, 1)) * 100.0 / count(*), 1) as weak_pct,
                   round(count(*) filter (where a.is_unknown) * 100.0 / count(*), 1) as unknown_pct
            from public.diagnostic_answers a join public.diagnostic_sessions x on x.id = a.session_id and x.status = 'completed'
            group by a.question_key) t), '[]'::jsonb),
    'report_viewed', coalesce((select sessions from ev where event = 'report_viewed'), 0),
    'pdf_downloaded', coalesce((select sessions from ev where event = 'pdf_downloaded'), 0),
    'retake_started', coalesce((select sessions from ev where event = 'retake_started'), 0),
    'cta_clicked', coalesce((select sessions from ev where event = 'cta_clicked'), 0),
    'signup_started', coalesce((select sessions from ev where event = 'signup_started'), 0),
    -- Não há integração que ligue o diagnóstico a uma assinatura: nada é contado aqui. Cliques e cadastros iniciados não são assinaturas.
    'subscriptions_from_diagnostic', null,
    'notes', 'Contagens de eventos são de sessões distintas. Visitantes que não iniciaram o diagnóstico não são medidos (sem consentimento).');
$$;

create function public.diagnostic_purge(p_older_than interval default interval '365 days')
returns integer
language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  if p_older_than < interval '30 days' then raise exception 'retention_too_short' using errcode = 'P0001'; end if;
  with gone as (delete from public.diagnostic_sessions where created_at < now() - p_older_than returning 1) select count(*) into n from gone;
  return n;
end $$;

-- ---------------------------------------------------------------------------
-- Permissões de execução: o padrão do Postgres concede a PUBLIC, então é revogado antes de conceder.
-- ---------------------------------------------------------------------------
revoke all on function public.diag_question_index(text), public.diag_question_dimension(text), public.diag_band15(numeric), public.diag_band100(integer),
  public.diag_session_id(text), public.diag_score(jsonb) from public, anon, authenticated;
revoke all on function public.diag_start(jsonb, boolean, boolean, text), public.diag_save_answer(text, text, integer), public.diag_get(text),
  public.diag_complete(text, jsonb, jsonb, text), public.diag_track(text, text, jsonb), public.diag_delete(text),
  public.diagnostic_metrics(), public.diagnostic_purge(interval) from public, anon, authenticated;

grant execute on function public.diag_start(jsonb, boolean, boolean, text), public.diag_save_answer(text, text, integer), public.diag_get(text),
  public.diag_complete(text, jsonb, jsonb, text), public.diag_track(text, text, jsonb), public.diag_delete(text) to anon, authenticated;
grant execute on function public.diagnostic_metrics(), public.diagnostic_purge(interval) to service_role;

commit;

-- ============ 2/4  Notificações (0017) ============
begin;
-- Notificações no celular (Web Push, gratuito): avisos de nova mensagem do WhatsApp e de aprovação pendente.
--
--  * push_inscricoes: cada aparelho em que alguém ativou as notificações (endereço do serviço de push do
--    navegador + chaves públicas do aparelho). Cada pessoa vê e apaga só as próprias; gravar é pela função.
--  * push_chaves: o par de chaves VAPID da Scalable (identifica o remetente para o Google, a Apple e a Mozilla).
--    Gerado pelo próprio servidor no primeiro uso; a chave privada fica criptografada com a chave do Vault.
--    Só o servidor lê.

create table if not exists public.push_inscricoes (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  company_id uuid not null references public.companies(id) on delete cascade,
  endpoint text not null unique check (endpoint like 'https://%' and char_length(endpoint) <= 1000),
  p256dh text not null check (p256dh ~ '^[A-Za-z0-9_-]{80,100}$'),
  auth text not null check (auth ~ '^[A-Za-z0-9_-]{16,30}$'),
  whatsapp boolean not null default true,
  aprovacoes boolean not null default true,
  aparelho text check (char_length(coalesce(aparelho, '')) <= 200),
  criado_em timestamptz not null default now(),
  ultimo_envio timestamptz,
  falhas integer not null default 0
);
create index if not exists push_inscricoes_company on public.push_inscricoes(company_id);
create index if not exists push_inscricoes_user on public.push_inscricoes(user_id);

alter table public.push_inscricoes enable row level security;
revoke all on public.push_inscricoes from anon, authenticated;
grant select, delete on public.push_inscricoes to authenticated;
grant update (whatsapp, aprovacoes) on public.push_inscricoes to authenticated;
create policy "cada um ve os proprios aparelhos" on public.push_inscricoes for select to authenticated
  using (user_id = (select auth.uid()));
create policy "cada um apaga os proprios aparelhos" on public.push_inscricoes for delete to authenticated
  using (user_id = (select auth.uid()));
create policy "cada um escolhe os proprios avisos" on public.push_inscricoes for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

-- Ativar neste aparelho. Se o mesmo navegador já estava com outra pessoa (aparelho compartilhado),
-- a inscrição passa para quem está entrando agora.
create or replace function public.push_inscrever(
  p_endpoint text, p_p256dh text, p_auth text, p_whatsapp boolean default true, p_aprovacoes boolean default true, p_aparelho text default null
) returns uuid
language plpgsql security definer set search_path = '' as $$
declare v_company uuid := public.my_company_id(); v_id uuid;
begin
  if auth.uid() is null or v_company is null then
    raise exception 'Entre na sua conta para ativar as notificações.' using errcode = '42501';
  end if;
  if p_endpoint is null or p_endpoint not like 'https://%' or char_length(p_endpoint) > 1000 then
    raise exception 'Endereço de notificação inválido.' using errcode = '22023';
  end if;
  if coalesce(p_p256dh, '') !~ '^[A-Za-z0-9_-]{80,100}$' or coalesce(p_auth, '') !~ '^[A-Za-z0-9_-]{16,30}$' then
    raise exception 'Chaves de notificação inválidas.' using errcode = '22023';
  end if;
  delete from public.push_inscricoes where endpoint = p_endpoint;
  insert into public.push_inscricoes (user_id, company_id, endpoint, p256dh, auth, whatsapp, aprovacoes, aparelho)
  values (auth.uid(), v_company, p_endpoint, p_p256dh, p_auth, coalesce(p_whatsapp, true), coalesce(p_aprovacoes, true), left(p_aparelho, 200))
  returning id into v_id;
  return v_id;
end $$;
revoke execute on function public.push_inscrever(text, text, text, boolean, boolean, text) from public, anon;
grant execute on function public.push_inscrever(text, text, text, boolean, boolean, text) to authenticated;

create table if not exists public.push_chaves (
  id smallint primary key default 1 check (id = 1),
  publica text not null check (publica ~ '^[A-Za-z0-9_-]{80,100}$'),
  privada text not null check (privada like 'enc:v1:%'),
  criado_em timestamptz not null default now()
);
alter table public.push_chaves enable row level security;
revoke all on public.push_chaves from anon, authenticated;

create or replace function public.push_chaves_criar(p_publica text, p_privada text) returns void
language sql security definer set search_path = '' as $$
  insert into public.push_chaves (id, publica, privada) values (1, p_publica, public.cifrar(p_privada))
  on conflict (id) do nothing
$$;
create or replace function public.push_chaves_obter() returns table (publica text, privada text)
language sql stable security definer set search_path = '' as $$
  select publica, public.decifrar(privada) from public.push_chaves where id = 1
$$;
revoke execute on function public.push_chaves_criar(text, text) from public, anon, authenticated;
revoke execute on function public.push_chaves_obter() from public, anon, authenticated;
grant execute on function public.push_chaves_criar(text, text) to service_role;
grant execute on function public.push_chaves_obter() to service_role;

commit;

-- ============ 3/4  Desempenho (0018) ============
begin;
-- Desempenho para crescer (só acrescenta: índices, funções de soma e ajustes de regra; nenhum dado muda).
-- Base: alertas do próprio Supabase (Database Linter) + medições com dados sintéticos de 200 clínicas.

-- 1) Chaves estrangeiras sem índice. Sem índice, apagar um paciente (ou uma conta) faz o banco varrer a tabela
--    INTEIRA de atendimentos, tarefas, conversas etc. de TODAS as clínicas para conferir as ligações.
--    Índices parciais (where ... is not null) ficam pequenos, porque a maioria dessas colunas fica vazia.
create index if not exists sales_customer_id on public.sales(customer_id) where customer_id is not null;
create index if not exists tasks_customer_id on public.tasks(customer_id) where customer_id is not null;
create index if not exists conversations_customer_id on public.conversations(customer_id) where customer_id is not null;
create index if not exists approvals_customer_id on public.approvals(customer_id) where customer_id is not null;
create index if not exists approvals_conversation_id on public.approvals(conversation_id) where conversation_id is not null;
create index if not exists approvals_message_id on public.approvals(message_id) where message_id is not null;
create index if not exists approvals_thread_id on public.approvals(thread_id) where thread_id is not null;
create index if not exists approvals_decided_by on public.approvals(decided_by) where decided_by is not null;
create index if not exists messages_company_created on public.messages(company_id, created_at desc);
create index if not exists anamneses_customer_id on public.anamneses(customer_id);
create index if not exists evolucoes_customer_id on public.evolucoes(customer_id);
create index if not exists evolucoes_agendamento_id on public.evolucoes(agendamento_id) where agendamento_id is not null;
create index if not exists evolucoes_profissional_id on public.evolucoes(profissional_id) where profissional_id is not null;
create index if not exists evolucoes_retifica_id on public.evolucoes(retifica_id) where retifica_id is not null;
create index if not exists agendamentos_servico_id on public.agendamentos(servico_id) where servico_id is not null;
create index if not exists agendamentos_criado_por on public.agendamentos(criado_por) where criado_por is not null;
create index if not exists agent_threads_user_id on public.agent_threads(user_id) where user_id is not null;
create index if not exists profissionais_user_id on public.profissionais(user_id) where user_id is not null;
create index if not exists convites_criado_por on public.convites(criado_por) where criado_por is not null;
create index if not exists billing_events_company_id on public.billing_events(company_id) where company_id is not null;
create index if not exists inscricoes_novidades_company_id on public.inscricoes_novidades(company_id) where company_id is not null;

-- 2) Listas ordenadas que as telas pedem (sem ordenar a lista toda da clínica a cada abertura)
create index if not exists customers_company_criado on public.customers(company_id, created_at desc);
create index if not exists approvals_company_status_criado on public.approvals(company_id, status, created_at desc);
create index if not exists conversations_company_ultima on public.conversations(company_id, last_message_at desc);

-- 3) Regras de acesso das "novidades" calculavam auth.uid() a cada linha (alerta auth_rls_initplan).
--    Mesma regra, agora calculada uma vez por consulta.
create or replace function pg_temp.uma_vez(expr text) returns text language plpgsql as $f$
begin
  if expr is null then return null; end if;
  if expr !~* 'select\s+auth\.uid\(\)' then expr := regexp_replace(expr, 'auth\.uid\(\)', '(select auth.uid())', 'g'); end if;
  if expr !~* 'select\s+auth\.jwt\(\)' then expr := regexp_replace(expr, 'auth\.jwt\(\)', '(select auth.jwt())', 'g'); end if;
  if expr !~* 'select\s+(public\.)?my_company_id\(\)' then expr := regexp_replace(expr, '(public\.)?my_company_id\(\)', '(select public.my_company_id())', 'g'); end if;
  return expr;
end $f$;
do $$
declare p record;
begin
  for p in select policyname, qual, with_check from pg_policies where schemaname = 'public' and tablename = 'inscricoes_novidades' loop
    if p.qual is not null and pg_temp.uma_vez(p.qual) <> p.qual then
      execute format('alter policy %I on public.inscricoes_novidades using (%s)', p.policyname, pg_temp.uma_vez(p.qual));
    end if;
    if p.with_check is not null and pg_temp.uma_vez(p.with_check) <> p.with_check then
      execute format('alter policy %I on public.inscricoes_novidades with check (%s)', p.policyname, pg_temp.uma_vez(p.with_check));
    end if;
  end loop;
end $$;

-- 4) Somas feitas no banco (em vez de baixar milhares de atendimentos para somar no navegador).
--    SECURITY INVOKER: valem as mesmas regras de acesso (RLS) de quem chama — cada clínica só soma o que é dela.
create or replace function public.atendimentos_por_paciente()
returns table (customer_id uuid, total numeric, ultimo date)
language sql stable security invoker set search_path = '' as $$
  select s.customer_id, sum(s.amount), max(s.sold_at)
  from public.sales s
  where s.status = 'paid' and s.customer_id is not null
  group by s.customer_id
$$;

create or replace function public.atendimentos_soma(p_status text, p_desde date default null)
returns table (total numeric, quantidade bigint)
language sql stable security invoker set search_path = '' as $$
  -- coalesce(...,'-infinity') em vez de "p_desde is null or ...": assim o banco usa o índice de data
  select coalesce(sum(s.amount), 0), count(*)
  from public.sales s
  where s.status = p_status and s.sold_at >= coalesce(p_desde, '-infinity'::date)
$$;

-- Início: totais por dia e por situação, os mais vendidos e os 6 atendimentos mais recentes (com o nome do
-- paciente), já somados no banco. Antes o navegador baixava todos os atendimentos de 150 dias para somar.
create or replace function public.painel_atendimentos(p_desde date, p_produtos_desde date)
returns json
language sql stable security invoker set search_path = '' as $$
  select json_build_object(
    'dias', coalesce((
      select json_agg(json_build_object('dia', d.sold_at, 'status', d.status, 'total', d.total, 'qtd', d.qtd) order by d.sold_at)
      from (select s.sold_at, s.status, sum(s.amount) as total, count(*) as qtd from public.sales s where s.sold_at >= p_desde group by s.sold_at, s.status) d
    ), '[]'::json),
    'produtos', coalesce((
      select json_agg(json_build_object('descricao', p.description, 'total', p.total) order by p.total desc)
      from (select s.description, sum(s.amount) as total from public.sales s where s.sold_at >= p_produtos_desde and s.status <> 'cancelled' group by s.description) p
    ), '[]'::json),
    'recentes', coalesce((
      select json_agg(r)
      from (
        select s.id, s.customer_id, s.description, s.amount, s.status, s.sold_at, s.created_at, c.name as paciente
        from public.sales s left join public.customers c on c.id = s.customer_id
        where s.sold_at >= p_desde and s.status <> 'cancelled'
        order by s.sold_at desc, s.created_at desc, s.id desc
        limit 6
      ) r
    ), '[]'::json)
  )
$$;
revoke execute on function public.painel_atendimentos(date, date) from public, anon;
grant execute on function public.painel_atendimentos(date, date) to authenticated;

-- Índices de cobertura: as somas leem só o índice, sem abrir cada linha da tabela
create index if not exists sales_company_status_data on public.sales(company_id, status, sold_at) include (amount);
create index if not exists sales_pagos_por_paciente on public.sales(company_id, customer_id) include (amount, sold_at)
  where status = 'paid' and customer_id is not null;

revoke execute on function public.atendimentos_por_paciente() from public, anon;
revoke execute on function public.atendimentos_soma(text, date) from public, anon;
grant execute on function public.atendimentos_por_paciente() to authenticated;
grant execute on function public.atendimentos_soma(text, date) to authenticated;

commit;

-- ============ 4/4  Vínculos só dentro da mesma clínica (0019) ============
begin;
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

commit;

notify pgrst, 'reload schema';

select item, case when ok then 'ok' else 'FALTOU' end as situacao from (values
  ('Raio-X', to_regprocedure('public.diag_start(jsonb,boolean,boolean,text)') is not null),
  ('Notificações', to_regclass('public.push_inscricoes') is not null),
  ('Desempenho', to_regprocedure('public.painel_atendimentos(date,date)') is not null),
  ('Isolamento entre clínicas', (select count(*) = 6 from pg_trigger where tgname = 'mesma_clinica'))
) as conferencia(item, ok);
