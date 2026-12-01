-- Function definitions for the `public` schema.
--
-- GENERATED, not hand-written: produced by
--   npx supabase db dump --db-url <stack> --schema public
-- and kept in that exact format, because `supabase db diff` compares against
-- it byte-for-byte and any reformatting produces a phantom diff (AGENTS.md).
--
-- Why all 117 are here. This file used to declare 5. The other 112 existed
-- only in migrations, so the declarative shadow database could not be
-- provisioned: 03_views.sql and 05_policies.sql reference functions that must
-- actually exist, and `db diff` failed on the first one it reached. That made
-- `db diff` unusable repo-wide, and every migration had to be hand-written.
-- Adding one function at a time only moved the failure to the next one.
--
-- `check_function_bodies = false` mirrors pg_dump's own preamble. 17 of these
-- are LANGUAGE sql, whose bodies Postgres validates at CREATE time; without
-- this, they would have to be topologically ordered by their dependencies
-- rather than left in the dump's own order.
--
-- To regenerate after changing a function: write the migration as usual, apply
-- it, then re-dump. Do not hand-edit a definition here.
SET check_function_bodies = false;
-- Mutating a relationship or exporting a context must not bridge a demo
-- bundle and production (or two different bundles). A caller may operate on
-- synthetic endpoints only while every endpoint resolves to the same active
-- run. Ordinary production-only operations remain unchanged.
CREATE OR REPLACE FUNCTION public.demo_assert_same_active_run(p_account_ids bigint[], p_action text DEFAULT 'operation'::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_requested_count integer;
  v_mapped_count integer;
  v_run_count integer;
  v_all_active boolean;
  v_has_unfinished boolean;
begin
  with requested as (
    select distinct account_id
    from unnest(coalesce(p_account_ids, array[]::bigint[])) as ids(account_id)
    where account_id is not null
  )
  select count(*) into v_requested_count from requested;

  if v_requested_count = 0 then
    return;
  end if;

  select exists (
    select 1
    from public.demo_run_accounts dra
    join public.demo_runs dr on dr.id = dra.run_id
    where dra.account_id = any(p_account_ids)
      and dr.status in ('seeding', 'active', 'clearing', 'failed')
  ) into v_has_unfinished;

  -- A production-only operation is not on the demo boundary at all.
  if not v_has_unfinished then
    return;
  end if;

  with requested as (
    select distinct account_id
    from unnest(coalesce(p_account_ids, array[]::bigint[])) as ids(account_id)
    where account_id is not null
  ), mapped as (
    select r.account_id, latest.run_id, latest.status
    from requested r
    left join lateral (
      select dr.id as run_id, dr.status
      from public.demo_run_accounts dra
      join public.demo_runs dr on dr.id = dra.run_id
      where dra.account_id = r.account_id
        and dr.status in ('seeding', 'active', 'clearing', 'failed')
      order by dr.id desc
      limit 1
    ) latest on true
  )
  select
    count(*) filter (where run_id is not null),
    count(distinct run_id),
    coalesce(bool_and(
      status = 'active'
      or (
        status = 'seeding'
        and (
          public.demo_seed_service_authorized(mapped.account_id)
          or exists (
          select 1
          from public.demo_run_users dru
          where dru.run_id = mapped.run_id
            and dru.user_id = auth.uid()
          )
        )
      )
    ), false)
  into v_mapped_count, v_run_count, v_all_active
  from mapped;

  if v_mapped_count <> v_requested_count
     or v_run_count <> 1
     or not v_all_active then
    raise exception 'demo boundary violation: % requires one active run for every endpoint',
      coalesce(p_action, 'operation')
      using errcode = 'check_violation';
  end if;
end;
$function$
;
-- Membership invites have only one account endpoint. If that account belongs
-- to a demo run, the not-yet-member caller must still be a synthetic actor
-- registered in that exact run; an active account membership alone is not an
-- acceptable proof because the invite is precisely what would create it.
CREATE OR REPLACE FUNCTION "public"."demo_assert_registered_actor"("p_account_id" bigint, "p_user_id" uuid, "p_action" text DEFAULT 'operation'::text) RETURNS void
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_run_id bigint;
  v_status text;
begin
  select dr.id, dr.status
  into v_run_id, v_status
  from public.demo_run_accounts dra
  join public.demo_runs dr on dr.id = dra.run_id
  where dra.account_id = p_account_id
    and dr.status in ('seeding', 'active', 'clearing', 'failed')
  order by dr.id desc
  limit 1;

  if not found then
    return;
  end if;

  if v_status = 'seeding' and public.demo_seed_service_authorized(p_account_id) then
    return;
  end if;

  if v_status not in ('seeding', 'active')
     or p_user_id is null
     or not exists (
       select 1
       from public.demo_run_users dru
       where dru.run_id = v_run_id and dru.user_id = p_user_id
     ) then
    raise exception 'demo boundary violation: % requires a registered synthetic actor',
      coalesce(p_action, 'operation')
      using errcode = 'check_violation';
  end if;
end;
$$;

CREATE OR REPLACE FUNCTION public.withdraw_demo_listing(p_run_id bigint, p_lease_token text, p_account_id bigint, p_single_id bigint, p_published_by_member_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_headers jsonb;
  v_run public.demo_runs%rowtype;
  v_listing_count integer;
  v_listing_id bigint;
  v_deleted_id bigint;
begin
  begin
    v_headers := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
  exception when others then
    raise exception 'demo listing withdrawal requires valid seed request headers' using errcode = 'insufficient_privilege';
  end;
  if coalesce(auth.role(), '') <> 'service_role'
     or p_run_id is null or p_run_id <= 0 or p_lease_token is null or p_lease_token = ''
     or p_account_id is null or p_account_id <= 0 or p_single_id is null or p_single_id <= 0
     or p_published_by_member_id is null or p_published_by_member_id <= 0
     or coalesce(v_headers->>'x-demo-run-id', '') <> p_run_id::text
     or coalesce(v_headers->>'x-demo-lease-token', '') <> p_lease_token then
    raise exception 'demo listing withdrawal requires the exact seed service lease' using errcode = 'insufficient_privilege';
  end if;

  -- Account UPDATE serializes against the write barrier's FOR KEY SHARE. The
  -- run lock and subject lock remain held until delete + tombstone commit.
  perform public.demo_lock_account_axes(array[p_account_id], 'update');
  select dr.* into strict v_run from public.demo_runs dr where dr.id = p_run_id for update;
  if v_run.lease_token is distinct from p_lease_token or v_run.operation is distinct from 'seed'
     or v_run.status is distinct from 'seeding' or v_run.lease_expires_at is null
     or v_run.lease_expires_at <= clock_timestamp()
     or not exists (select 1 from public.demo_run_accounts dra where dra.run_id = p_run_id and dra.account_id = p_account_id) then
    raise exception 'demo seed lease or account ownership was not found' using errcode = 'insufficient_privilege';
  end if;
  if not exists (
    select 1
    from public.account_members am
    join public.demo_run_users dru on dru.run_id = p_run_id and dru.user_id = am.user_id
    join public.demo_run_actor_intents dai on dai.run_id = dru.run_id and dai.actor_key = dru.actor_key and dai.auth_user_id = dru.user_id and dai.state = 'reconciled'
    where am.id = p_published_by_member_id and am.account_id = p_account_id and am.status = 'active'
      and am.role in ('parent_admin', 'self_manager')
  ) then
    raise exception 'demo listing publisher is not registered in this run' using errcode = 'insufficient_privilege';
  end if;
  perform 1 from public.singles where id = p_single_id and account_id = p_account_id for update;
  if not found then
    raise exception 'demo withdrawal single is not owned by the registered account' using errcode = 'foreign_key_violation';
  end if;
  select count(*), min(l.id) into v_listing_count, v_listing_id
  from public.listings l
  where l.account_id = p_account_id and l.listing_type = 'single'
    and l.single_id = p_single_id and l.published_by_member_id = p_published_by_member_id;
  if v_listing_count = 0 then
    if exists (select 1 from public.listing_withdrawal_locks ll where ll.account_id = p_account_id and ll.single_id = p_single_id) then
      return jsonb_build_object('outcome', 'already_withdrawn', 'single_id', p_single_id);
    end if;
    raise exception 'demo listing withdrawal deleted zero rows' using errcode = 'check_violation';
  elsif v_listing_count > 1 then
    raise exception 'demo listing withdrawal was ambiguous' using errcode = 'cardinality_violation';
  end if;
  if not exists (select 1 from public.demo_run_resources where run_id = p_run_id and resource_type = 'listing' and resource_id = v_listing_id) then
    raise exception 'demo listing withdrawal is missing its registered listing resource' using errcode = 'check_violation';
  end if;
  delete from public.listings where id = v_listing_id and account_id = p_account_id and listing_type = 'single' and single_id = p_single_id returning id into v_deleted_id;
  if v_deleted_id is null then raise exception 'demo listing withdrawal deleted zero rows' using errcode = 'check_violation'; end if;
  if exists (select 1 from public.listings where account_id = p_account_id and listing_type = 'single' and single_id = p_single_id) then
    raise exception 'demo listing withdrawal left a same-subject listing' using errcode = 'check_violation';
  end if;
  insert into public.listing_withdrawal_locks (account_id, single_id) values (p_account_id, p_single_id) on conflict (single_id) do nothing;
  if not exists (select 1 from public.listing_withdrawal_locks where account_id = p_account_id and single_id = p_single_id) then
    raise exception 'demo listing withdrawal lock was not created' using errcode = 'check_violation';
  end if;
  delete from public.demo_run_resources where run_id = p_run_id and resource_type = 'listing' and resource_id = v_listing_id;
  insert into public.demo_run_resources (run_id, resource_type, resource_id) values (p_run_id, 'listing_withdrawal', p_single_id) on conflict (run_id, resource_type, resource_id) do nothing;
  return jsonb_build_object('outcome', 'withdrawn', 'listing_id', v_deleted_id, 'single_id', p_single_id);
exception when no_data_found then
  raise exception 'demo seed lease or account ownership was not found' using errcode = 'insufficient_privilege';
end;
$function$;

CREATE OR REPLACE FUNCTION public.fence_demo_cleanup(p_run_id bigint, p_lease_token text, p_operation text DEFAULT 'seed'::text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_run public.demo_runs%rowtype; v_accounts bigint[];
begin
  if coalesce(auth.role(), '') <> 'service_role' or p_operation <> 'seed' then raise exception 'demo cleanup requires the seed service role' using errcode = 'insufficient_privilege'; end if;
  select array_agg(account_id order by account_id) into v_accounts from public.demo_run_accounts where run_id = p_run_id;
  perform public.demo_lock_account_axes(v_accounts, 'update');
  select dr.* into strict v_run from public.demo_runs dr where dr.id = p_run_id for update;
  if v_run.lease_token is distinct from p_lease_token or v_run.operation is distinct from p_operation or v_run.status is distinct from 'seeding' or v_run.lease_expires_at is null or v_run.lease_expires_at <= clock_timestamp() then raise exception 'demo run % lease is stale or fenced', p_run_id using errcode = 'serialization_failure'; end if;
  return true;
exception when no_data_found then raise exception 'demo run % lease is stale or fenced', p_run_id using errcode = 'serialization_failure';
end;
$function$;

CREATE OR REPLACE FUNCTION public.delete_demo_cleanup_rows(p_run_id bigint, p_lease_token text, p_table_name text, p_operation text DEFAULT 'seed'::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_run public.demo_runs%rowtype; v_accounts bigint[]; v_deleted bigint;
begin
  if coalesce(auth.role(), '') <> 'service_role' or p_operation <> 'seed' or p_table_name not in ('inbox_items','message_notifications','task_notifications','tasks','reference_links','redts','shidduch_education','resume_photos','resumes','entity_files','medical_notes','shidduchim_external_links','date_records','listing_withdrawal_locks','shidduchim','references','shadchanim','single_preferences','single_notes','singles','invites','listings','share_links','analytics_events','trusted_senders','outbound_share_history') then
    raise exception 'invalid or unauthorized demo cleanup table' using errcode = 'insufficient_privilege';
  end if;
  select array_agg(account_id order by account_id) into v_accounts from public.demo_run_accounts where run_id = p_run_id;
  perform public.demo_lock_account_axes(v_accounts, 'update');
  select dr.* into strict v_run from public.demo_runs dr where dr.id = p_run_id for update;
  if v_run.lease_token is distinct from p_lease_token or v_run.operation is distinct from p_operation or v_run.status is distinct from 'seeding' or v_run.lease_expires_at is null or v_run.lease_expires_at <= clock_timestamp() then raise exception 'demo run % lease is stale or fenced', p_run_id using errcode = 'serialization_failure'; end if;
  execute format('delete from public.%I where account_id = any($1)', p_table_name) using v_accounts;
  get diagnostics v_deleted = row_count;
  return v_deleted;
exception when no_data_found then raise exception 'demo run % lease is stale or fenced', p_run_id using errcode = 'serialization_failure';
end;
$function$;

CREATE OR REPLACE FUNCTION public.delete_demo_actor_rows(p_run_id bigint, p_lease_token text, p_actor_key text, p_user_id uuid, p_operation text DEFAULT 'seed'::text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_run public.demo_runs%rowtype; v_accounts bigint[];
begin
  if coalesce(auth.role(), '') <> 'service_role' or p_operation <> 'seed' then raise exception 'demo actor cleanup requires the seed service role' using errcode = 'insufficient_privilege'; end if;
  select array_agg(account_id order by account_id) into v_accounts from public.demo_run_accounts where run_id = p_run_id;
  perform public.demo_lock_account_axes(v_accounts, 'update');
  select dr.* into strict v_run from public.demo_runs dr where dr.id = p_run_id for update;
  if v_run.lease_token is distinct from p_lease_token or v_run.operation is distinct from p_operation or v_run.status is distinct from 'seeding' or v_run.lease_expires_at is null or v_run.lease_expires_at <= clock_timestamp() or not exists (select 1 from public.demo_run_users where run_id = p_run_id and actor_key = p_actor_key and user_id = p_user_id) or not exists (select 1 from public.demo_run_actor_intents where run_id = p_run_id and actor_key = p_actor_key and auth_user_id = p_user_id and state = 'reconciled') then
    raise exception 'demo actor cleanup identity is stale or fenced' using errcode = 'serialization_failure';
  end if;
  delete from public.account_members where user_id = p_user_id and account_id = any(v_accounts);
  delete from public.member_state where user_id = p_user_id;
  delete from public.members where user_id = p_user_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.delete_demo_resource(p_run_id bigint, p_lease_token text, p_resource_type text, p_resource_id bigint, p_operation text DEFAULT 'seed'::text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_run public.demo_runs%rowtype; v_accounts bigint[]; v_table_name text; v_deleted bigint;
begin
  if coalesce(auth.role(), '') <> 'service_role' or p_operation <> 'seed' then raise exception 'demo resource cleanup requires the seed service role' using errcode = 'insufficient_privilege'; end if;
  select array_agg(account_id order by account_id) into v_accounts from public.demo_run_accounts where run_id = p_run_id;
  perform public.demo_lock_account_axes(v_accounts, 'update');
  select dr.* into strict v_run from public.demo_runs dr where dr.id = p_run_id for update;
  if v_run.lease_token is distinct from p_lease_token or v_run.operation is distinct from p_operation or v_run.status is distinct from 'seeding' or v_run.lease_expires_at is null or v_run.lease_expires_at <= clock_timestamp() then raise exception 'demo run % lease is stale or fenced', p_run_id using errcode = 'serialization_failure'; end if;
  perform public.assert_demo_resource_ownership(p_run_id, p_resource_type, p_resource_id, false);
  v_table_name := case p_resource_type when 'connection' then 'connections' when 'connection_invite' then 'connection_invites' when 'child_grant' then 'child_grants' when 'invite' then 'invites' when 'single_preference' then 'single_preferences' when 'single_note' then 'single_notes' else null end;
  if v_table_name is null then return 0; end if;
  execute format('delete from public.%I where id = $1', v_table_name) using p_resource_id;
  get diagnostics v_deleted = row_count;
  return v_deleted;
exception when no_data_found then raise exception 'demo run % lease is stale or fenced', p_run_id using errcode = 'serialization_failure';
end;
$function$;

-- Domain RPCs call this while the official bundle is still seeding. Keeping
-- the registration in the same transaction as the relationship INSERT closes
-- the response-loss window between a successful token/relationship write and
-- the edge function's separate manifest request. Ordinary production calls
-- have no matching seeding run and remain unchanged.
CREATE OR REPLACE FUNCTION "public"."demo_register_seed_resource"("p_resource_type" text, "p_resource_id" bigint, "p_account_id" bigint) RETURNS void
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_run_id bigint;
begin
  select dr.id into v_run_id
  from public.demo_runs dr
  join public.demo_run_accounts dra on dra.run_id = dr.id
  join public.demo_run_users dru on dru.run_id = dr.id
  where dr.status = 'seeding'
    and dra.account_id = p_account_id
    and (
      (auth.uid() is not null and dru.user_id = auth.uid())
      or (auth.uid() is null and public.demo_seed_service_authorized(p_account_id))
    )
  order by dr.id desc
  limit 1;

  if v_run_id is null then
    return;
  end if;

  perform public.assert_demo_resource_ownership(
    v_run_id, p_resource_type, p_resource_id, true
  );
  insert into public.demo_run_resources (run_id, resource_type, resource_id)
  values (v_run_id, p_resource_type, p_resource_id)
  on conflict (run_id, resource_type, resource_id) do nothing;
end;
$$;

-- A marked service request is a seed write only when the database can still
-- prove the exact run lease. Header presence alone is not authorization; it
-- merely tells the write barrier to evaluate the lease-fenced branch below.
CREATE OR REPLACE FUNCTION "public"."demo_seed_request_marked"() RETURNS boolean
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_headers jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    return false;
  end if;
  v_headers := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
  return (
    nullif(coalesce(v_headers->>'x-demo-run-id', v_headers->>'X-Demo-Run-Id'), '') is not null
    and nullif(coalesce(v_headers->>'x-demo-lease-token', v_headers->>'X-Demo-Lease-Token'), '') is not null
  );
exception when others then
  return false;
end;
$$;

-- member_state has no account_id column, so it needs its own marker-aware
-- trigger. A seed may set or clear a synthetic actor's context only for the
-- exact live run that owns both the old and new account endpoints.
CREATE OR REPLACE FUNCTION "public"."enforce_demo_member_state_write"() RETURNS trigger
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if not public.demo_seed_request_marked() then
    return case when tg_op = 'DELETE' then old else new end;
  end if;

  if exists (
    select 1
    from unnest(array_remove(array[
      case when tg_op <> 'INSERT' then old.active_account_id else null end,
      case when tg_op <> 'DELETE' then new.active_account_id else null end
    ], null::bigint)) requested(account_id)
    join public.demo_run_accounts dra on dra.account_id = requested.account_id
    join public.demo_runs dr on dr.id = dra.run_id
    where dr.status in ('seeding', 'active', 'clearing', 'failed')
      and not public.demo_seed_service_authorized(requested.account_id)
  ) then
    raise exception 'demo member state write is stale or fenced'
      using errcode = 'serialization_failure';
  end if;

  return case when tg_op = 'DELETE' then old else new end;
end;
$$;

-- Runtime simulated receipts are registered in the same transaction as the
-- row that creates them. Edge registration remains idempotent proof, but
-- clear never depends on a second HTTP round trip.
CREATE OR REPLACE FUNCTION "public"."register_demo_runtime_resource"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_row jsonb := to_jsonb(new);
  v_resource_type text;
  v_resource_id bigint;
  v_account_id bigint;
  v_connection_id bigint;
  v_run_id bigint;
  v_demo_endpoint_count integer;
  v_demo_run_count integer;
begin
  if coalesce((v_row->>'simulated')::boolean, false) is not true then return new; end if;
  v_resource_id := (v_row->>'id')::bigint;
  v_resource_type := case tg_table_name
    when 'share_access_log' then 'share_access_log'
    when 'message_notifications' then 'message_notification'
    when 'task_notifications' then 'task_notification'
    else null
  end;
  if v_resource_type is null or v_resource_id is null then return new; end if;

  if tg_table_name = 'share_access_log' then
    select sl.account_id into v_account_id from public.share_links sl
    where sl.id = (v_row->>'share_link_id')::bigint;
  elsif tg_table_name = 'task_notifications' then
    v_account_id := (v_row->>'account_id')::bigint;
  else
    v_account_id := nullif(v_row->>'account_id', '')::bigint;
    v_connection_id := nullif(v_row->>'connection_id', '')::bigint;
  end if;

  if v_connection_id is not null then
    select count(distinct dra.account_id), count(distinct dr.id)
      into v_demo_endpoint_count, v_demo_run_count
    from public.demo_run_accounts dra
    join public.demo_runs dr on dr.id = dra.run_id
    join public.connections c on c.id = v_connection_id
    where dr.status in ('seeding', 'active', 'clearing', 'failed')
      and dra.account_id in (c.household_account_id, c.shadchanus_account_id);
    if v_demo_endpoint_count = 1 then
      raise exception 'demo runtime notification cannot cross a production connection'
        using errcode = 'check_violation';
    end if;
    if v_demo_endpoint_count > 1 and v_demo_run_count <> 1 then
      raise exception 'demo runtime notification cannot cross different demo runs'
        using errcode = 'check_violation';
    end if;
    select dr.id into v_run_id
    from public.connections c
    join public.demo_run_accounts d1 on d1.account_id = c.household_account_id
    join public.demo_run_accounts d2 on d2.run_id = d1.run_id
                                      and d2.account_id = c.shadchanus_account_id
    join public.demo_runs dr on dr.id = d1.run_id
    where c.id = v_connection_id
      and dr.status in ('seeding', 'active', 'clearing', 'failed')
    limit 1;
    if v_demo_endpoint_count > 1 and v_run_id is null then
      raise exception 'demo runtime notification requires one exact demo run'
        using errcode = 'check_violation';
    end if;
  elsif v_account_id is not null then
    select dr.id into v_run_id
    from public.demo_run_accounts dra
    join public.demo_runs dr on dr.id = dra.run_id
    where dra.account_id = v_account_id
      and dr.status in ('seeding', 'active', 'clearing', 'failed')
    order by dr.id desc
    limit 1;
  end if;

  if v_run_id is not null then
    insert into public.demo_run_resources (run_id, resource_type, resource_id)
    values (v_run_id, v_resource_type, v_resource_id)
    on conflict (run_id, resource_type, resource_id) do nothing;
  elsif v_connection_id is not null and v_demo_endpoint_count > 0 then
    raise exception 'demo runtime notification was not registered to an exact run'
      using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."accept_child_grant"("p_token" "text") RETURNS "public"."child_grants"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_grant public.child_grants;
  v_grantee_account_id bigint := public.current_context_id();
  v_target_account_id bigint;
  v_lock_account_id bigint;
  v_lock_accounts bigint[];
  v_grantee_kind text;
  v_member_role text;
begin
  select * into v_grant
  from public.child_grants
  where token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex');

  if not found or v_grant.status <> 'pending' or v_grant.expires_at <= now() then
    raise exception 'This child grant is invalid, expired, or has already been used.'
      using errcode = 'check_violation';
  end if;

  if v_grantee_account_id is null or not exists (
    select 1 from public.account_members am
    where am.account_id = v_grantee_account_id
      and am.user_id = auth.uid()
      and am.status = 'active'
  ) then
    raise exception 'accept_child_grant requires an active membership of the current context'
      using errcode = 'insufficient_privilege';
  end if;
  perform public.demo_assert_registered_actor(v_grantee_account_id, auth.uid(), 'child grant acceptance');

  select kind into v_grantee_kind from public.accounts where id = v_grantee_account_id;
  if v_grantee_kind not in ('household', 'shadchanus') then
    raise exception 'a child grant can only be accepted by a household or shadchanus context'
      using errcode = 'check_violation';
  end if;

  select account_id into v_target_account_id
  from public.singles
  where id = v_grant.target_single_id
  for share;

  v_lock_accounts := array[
    v_grant.proposer_account_id,
    v_target_account_id,
    v_grantee_account_id
  ];
  for v_lock_account_id in
    select distinct account_id
    from unnest(v_lock_accounts) requested(account_id)
    where account_id is not null
    order by account_id
  loop
    perform public.account_storage_lock(v_lock_account_id);
  end loop;
  perform public.demo_lock_account_axes(v_lock_accounts, 'update');

  -- The plain read above only identifies the parent and endpoint accounts.
  -- Re-read the child row after the ordered account locks so a concurrent
  -- revoke, acceptance, or endpoint change cannot be overwritten.
  select * into v_grant
  from public.child_grants
  where token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
  for update;

  if not found or v_grant.status <> 'pending' or v_grant.expires_at <= now() then
    raise exception 'This child grant is invalid, expired, or has already been used.'
      using errcode = 'check_violation';
  end if;

  select account_id into v_target_account_id
  from public.singles
  where id = v_grant.target_single_id
  for share;

  if v_grantee_account_id is null or not exists (
    select 1 from public.account_members am
    where am.account_id = v_grantee_account_id
      and am.user_id = auth.uid()
      and am.status = 'active'
  ) then
    raise exception 'accept_child_grant requires an active membership of the current context'
      using errcode = 'insufficient_privilege';
  end if;
  perform public.demo_assert_registered_actor(v_grantee_account_id, auth.uid(), 'child grant acceptance');

  select kind into v_grantee_kind from public.accounts where id = v_grantee_account_id;
  if v_grantee_kind not in ('household', 'shadchanus') then
    raise exception 'a child grant can only be accepted by a household or shadchanus context'
      using errcode = 'check_violation';
  end if;

  perform public.demo_assert_same_active_run(
    array[v_grant.proposer_account_id, v_target_account_id, v_grantee_account_id],
    'child grant acceptance'
  );

  -- The recipient may be a household owner, helper, or standalone shadchan.
  -- The grant remains scoped to the one target child in every read/write
  -- policy after acceptance.
  select role into v_member_role
  from public.account_members
  where account_id = v_grantee_account_id and user_id = auth.uid() and status = 'active';

  if v_member_role not in ('parent_admin', 'self_manager', 'helper', 'shadchan') then
    raise exception 'only an authorized household member or shadchan may accept a child grant'
      using errcode = 'insufficient_privilege';
  end if;

  update public.child_grants
  set status = 'accepted', grantee_account_id = v_grantee_account_id, accepted_at = now()
  where id = v_grant.id
  returning * into v_grant;

  return v_grant;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."accept_connection_invite"("p_token" "text") RETURNS "public"."connections"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_invite public.connection_invites;
  v_acceptor_account_id bigint := public.current_context_id();
  v_acceptor_kind text;
  v_household_account_id bigint;
  v_shadchanus_account_id bigint;
  v_shadchanus_name text;
  v_connection public.connections;
begin
  select * into v_invite
  from public.connection_invites
  where token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
  for update;

  if not found or v_invite.status <> 'pending' or v_invite.expires_at <= now() then
    raise exception 'This connection invite is invalid, expired, or has already been used.'
      using errcode = 'check_violation';
  end if;

  if v_acceptor_account_id is null or not exists (
    select 1 from public.account_members am
    where am.account_id = v_acceptor_account_id and am.user_id = auth.uid() and am.status = 'active'
  ) then
    raise exception 'accept_connection_invite requires an active membership of the current context'
      using errcode = 'insufficient_privilege';
  end if;
  perform public.demo_assert_registered_actor(v_acceptor_account_id, auth.uid(), 'connection invite acceptance');

  select kind into v_acceptor_kind from public.accounts where id = v_acceptor_account_id;

  perform public.demo_assert_same_active_run(
    array[v_invite.inviter_account_id, v_acceptor_account_id],
    'connection invite acceptance'
  );

  if v_acceptor_kind = v_invite.inviter_kind then
    raise exception 'a connection links a household and a shadchanus context, not two of the same kind'
      using errcode = 'check_violation';
  end if;

  if v_acceptor_kind = 'household' then
    v_household_account_id := v_acceptor_account_id;
    v_shadchanus_account_id := v_invite.inviter_account_id;
  else
    v_household_account_id := v_invite.inviter_account_id;
    v_shadchanus_account_id := v_acceptor_account_id;
  end if;

  select name into v_shadchanus_name from public.accounts where id = v_shadchanus_account_id;

  -- Story 8.5 (AC-2): the mirror-image snapshot of v_shadchanus_name above —
  -- taken at the same moment, for the same reason (the household caller's
  -- own RLS never lets a shadchanus caller read `accounts` back the other
  -- way). See household_account_name's own comment in 01_tables.sql.
  insert into public.connections (
    household_account_id, shadchanus_account_id, status,
    proposed_by_account_id, accepted_at, household_account_name
  ) values (
    v_household_account_id, v_shadchanus_account_id, 'accepted',
    v_invite.inviter_account_id, now(),
    (select name from public.accounts where id = v_household_account_id)
  )
  returning * into v_connection;

  perform public.demo_register_seed_resource(
    'connection', v_connection.id, v_acceptor_account_id
  );

  insert into public.shadchanim (account_id, name, connection_id)
  values (v_household_account_id, v_shadchanus_name, v_connection.id);

  update public.connection_invites
  set status = 'accepted', accepted_by_account_id = v_acceptor_account_id, accepted_at = now()
  where id = v_invite.id;

  return v_connection;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."accept_invite"("p_token" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_user_id uuid := auth.uid();
  v_email text;
  v_invite public.invites;
  v_membership_id bigint;
begin
  if v_user_id is null then
    raise exception 'accept_invite requires an authenticated caller'
      using errcode = 'insufficient_privilege';
  end if;

  select email into v_email from auth.users where id = v_user_id;

  select i.* into v_invite
  from public.invites i
  where i.token = p_token
    and lower(i.email) = lower(coalesce(v_email, ''));

  if not found then
    raise exception 'This invite is invalid, expired, or has already been used.'
      using errcode = 'check_violation';
  end if;

  if v_invite.status = 'accepted' and exists (
    select 1 from public.account_members
    where account_id = v_invite.account_id and user_id = v_user_id
  ) then
    return;
  end if;

  if v_invite.expires_at <= now() then
    raise exception 'This invite is invalid, expired, or has already been used.'
      using errcode = 'check_violation';
  end if;

  -- Story 6.1 review fix (BLOCKER #2): a `role = 'single'` invite that
  -- predates this story's `target_single_id` column (Epic 2 shipped
  -- `single` as an ordinary invitable household role two epics earlier) can
  -- have no target. `invites_role_target_check` (01_tables.sql) is
  -- deliberately NOT VALID forever rather than backfilled or deleted (the
  -- migration-data-safety guard forbids both for a pre-existing row), which
  -- means the UPDATE just below WOULD still raise for such a row — but as a
  -- raw constraint-violation error, not this function's own vocabulary.
  -- Catching it here first turns it into the exact same friendly message
  -- every other unhonourable invite gets: it can never be linked under the
  -- invariant this story establishes, so it is refused the same way an
  -- expired or already-used one is, never a leaked implementation detail.
  if v_invite.role = 'single' and v_invite.target_single_id is null then
    raise exception 'This invite is invalid, expired, or has already been used.'
      using errcode = 'check_violation';
  end if;

  perform public.demo_assert_same_active_run(
    array[v_invite.account_id],
    'membership invite acceptance'
  );
  perform public.demo_assert_registered_actor(
    v_invite.account_id,
    v_user_id,
    'membership invite acceptance'
  );

  -- Review finding #4 (2.8): claim the invite atomically BEFORE inserting
  -- the membership, re-checking `status = 'pending'` in the UPDATE's WHERE
  -- clause rather than relying on the plain SELECT read above (which a
  -- concurrent revoke_invite() could invalidate between this function's
  -- read and its write). See revoke_invite()'s matching comment for why the
  -- WHERE-clause re-check — not an explicit lock — is what makes the two
  -- functions mutually exclusive on the same row: whichever commits first
  -- wins, the other's UPDATE affects zero rows and raises here instead of
  -- creating a membership for an invite the admin just revoked.
  update public.invites
  set status = 'accepted', accepted_at = now()
  where id = v_invite.id and status = 'pending';

  if not found then
    raise exception 'This invite is invalid, expired, or has already been used.'
      using errcode = 'check_violation';
  end if;

  insert into public.account_members (account_id, user_id, role, invited_by, status)
  values (v_invite.account_id, v_user_id, v_invite.role, v_invite.invited_by, 'active')
  returning id into v_membership_id;

  -- Story 6.1 (AC-3/AC-4): a `role = 'single'` invite always carries a
  -- target (the table's check constraint), so this branch is the ONLY place
  -- `singles.member_id` is ever set from an invite. Fails closed even if the
  -- target became linked in the window between invite and acceptance (e.g.
  -- via add_persona('single')) — never silently reassigned.
  if v_invite.target_single_id is not null then
    update public.singles
    set member_id = v_membership_id
    where id = v_invite.target_single_id
      and account_id = v_invite.account_id
      and member_id is null;

    if not found then
      raise exception 'single % is already linked to a login, or does not belong to this household', v_invite.target_single_id
        using errcode = 'check_violation';
    end if;
  end if;
end;
$$;

-- The official seed accepts a membership invite for a synthetic actor that
-- already belongs to another demo context.  The browser-facing accept_invite
-- path must retain its global active-demo persona fence, so this separate
-- service-only route proves the exact seed headers, run lease, invite account,
-- and registered actor before performing the same atomic invite transition.
CREATE OR REPLACE FUNCTION "public"."accept_demo_invite"("p_run_id" bigint, "p_lease_token" text, "p_token" "uuid", "p_actor_user_id" "uuid") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_headers jsonb;
  v_invite public.invites;
  v_actor_email text;
  v_membership_id bigint;
begin
  v_headers := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
  if coalesce(auth.role(), '') <> 'service_role'
     or p_run_id is null
     or p_lease_token is null
     or p_token is null
     or p_actor_user_id is null
     or coalesce(v_headers->>'x-demo-run-id', v_headers->>'X-Demo-Run-Id', '') <> p_run_id::text
     or coalesce(v_headers->>'x-demo-lease-token', v_headers->>'X-Demo-Lease-Token', '') <> p_lease_token
     or not public.demo_seed_service_authorized() then
    raise exception 'demo invite acceptance requires the exact seed service lease'
      using errcode = 'insufficient_privilege';
  end if;

  select i.* into v_invite
  from public.invites i
  where i.token = p_token;

  if not found then
    raise exception 'This invite is invalid, expired, or has already been used.'
      using errcode = 'check_violation';
  end if;

  if not exists (
    select 1
    from public.demo_run_accounts dra
    where dra.run_id = p_run_id and dra.account_id = v_invite.account_id
  ) then
    raise exception 'demo invite does not belong to the exact seed run'
      using errcode = 'check_violation';
  end if;

  select email into v_actor_email
  from auth.users
  where id = p_actor_user_id;
  if v_actor_email is null or lower(v_actor_email) <> lower(v_invite.email) then
    raise exception 'demo invite actor email does not match the invite'
      using errcode = 'check_violation';
  end if;

  if not exists (
    select 1
    from public.demo_run_users dru
    where dru.run_id = p_run_id and dru.user_id = p_actor_user_id
  ) then
    raise exception 'demo invite actor is not registered in the exact seed run'
      using errcode = 'check_violation';
  end if;

  if v_invite.status = 'accepted' and exists (
    select 1 from public.account_members
    where account_id = v_invite.account_id
      and user_id = p_actor_user_id
      and status = 'active'
  ) then
    return;
  end if;

  if v_invite.expires_at <= clock_timestamp() then
    raise exception 'This invite is invalid, expired, or has already been used.'
      using errcode = 'check_violation';
  end if;

  if v_invite.role = 'single' and v_invite.target_single_id is null then
    raise exception 'This invite is invalid, expired, or has already been used.'
      using errcode = 'check_violation';
  end if;

  perform public.demo_assert_same_active_run(
    array[v_invite.account_id],
    'demo membership invite acceptance'
  );

  update public.invites
  set status = 'accepted', accepted_at = now()
  where id = v_invite.id
    and status = 'pending'
    and expires_at > clock_timestamp();

  if not found then
    raise exception 'This invite is invalid, expired, or has already been used.'
      using errcode = 'check_violation';
  end if;

  insert into public.account_members (account_id, user_id, role, invited_by, status)
  values (v_invite.account_id, p_actor_user_id, v_invite.role, v_invite.invited_by, 'active')
  returning id into v_membership_id;

  if v_invite.target_single_id is not null then
    update public.singles
    set member_id = v_membership_id
    where id = v_invite.target_single_id
      and account_id = v_invite.account_id
      and member_id is null;

    if not found then
      raise exception 'single % is already linked to a login, or does not belong to this household', v_invite.target_single_id
        using errcode = 'check_violation';
    end if;
  end if;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."account_has_domain_data"("p_account_id" bigint) RETURNS boolean
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select
       exists (select 1 from public.singles where account_id = p_account_id)
    or exists (select 1 from public.shadchanim where account_id = p_account_id)
    or exists (select 1 from public."references" where account_id = p_account_id)
    or exists (select 1 from public.shidduchim where account_id = p_account_id)
    or exists (select 1 from public.shidduch_stage_transitions where account_id = p_account_id)
    or exists (select 1 from public.resumes where account_id = p_account_id)
    or exists (select 1 from public.reference_links where account_id = p_account_id)
    or exists (select 1 from public.date_records where account_id = p_account_id)
    or exists (select 1 from public.redts where account_id = p_account_id)
    or exists (select 1 from public.shidduch_education where account_id = p_account_id)
    or exists (select 1 from public.shidduchim_external_links where account_id = p_account_id)
    or exists (select 1 from public.interactions where account_id = p_account_id)
    or exists (select 1 from public.identity_signals where account_id = p_account_id)
    or exists (select 1 from public.inbox_items where account_id = p_account_id)
    -- A queued Inbox object is a live cleanup obligation. Letting account
    -- disposal cascade this row would orphan the Storage object permanently.
    or exists (select 1 from public.inbox_attachment_purge where account_id = p_account_id)
    -- Shidduch object/prefix/quarantine work is equally live. Account
    -- deletion must not cascade this queue before the Storage drain.
    or exists (select 1 from public.storage_purge_queue where account_id = p_account_id)
    or exists (select 1 from public.tasks where account_id = p_account_id)
    or exists (select 1 from public.outbound_share_history where account_id = p_account_id);
$$;

CREATE OR REPLACE FUNCTION "public"."activate_context_for"("p_user_id" "uuid", "p_account_id" bigint) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  insert into public.member_state (user_id, active_account_id, updated_at)
  values (p_user_id, p_account_id, now())
  on conflict (user_id) do update
    set active_account_id = excluded.active_account_id,
        updated_at = excluded.updated_at;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."activate_first_context"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if new.user_id is null then
    return new;
  end if;

  if not exists (
    select 1
    from public.member_state ms
      join public.account_members am
        on am.user_id = ms.user_id
       and am.account_id = ms.active_account_id
       and am.status = 'active'
    where ms.user_id = new.user_id
  ) then
    perform public.activate_context_for(new.user_id, new.account_id);
  end if;

  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."add_education"("p_shidduchim_id" bigint, "p_kind" "text" DEFAULT 'seminary'::"text", "p_name_en" "text" DEFAULT NULL::"text", "p_name_he" "text" DEFAULT NULL::"text", "p_start_year" integer DEFAULT NULL::integer, "p_end_year" integer DEFAULT NULL::integer) RETURNS SETOF "public"."shidduch_education"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
begin
  v_account_id := public.current_context_id();

  if not exists (
    select 1 from public.shidduchim s
    where s.id = p_shidduchim_id and s.account_id = v_account_id
  ) then
    raise exception 'shidduch % not found in current account', p_shidduchim_id;
  end if;

  if coalesce(p_kind, 'seminary') not in ('seminary', 'yeshiva', 'school', 'college', 'other') then
    raise exception 'invalid school kind: %', p_kind using errcode = 'check_violation';
  end if;

  return query
  insert into public.shidduch_education (
    account_id, shidduchim_id, kind, name_en, name_he, start_year, end_year
  ) values (
    v_account_id, p_shidduchim_id, coalesce(p_kind, 'seminary'),
    p_name_en, p_name_he, p_start_year, p_end_year
  )
  returning *;
end;
$$;

-- The demo intent is created before the browser asks add_persona() to create
-- anything. Linking it here closes the add_persona-success/seed-failure
-- refresh gap without making ordinary persona provisioning a demo request.
CREATE OR REPLACE FUNCTION "public"."link_demo_onboarding_intent"(
  "p_user_id" uuid,
  "p_account_id" bigint,
  "p_allow_new_account" boolean DEFAULT false
) RETURNS void
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_intent public.demo_onboarding_intents;
begin
  if p_user_id is distinct from auth.uid() then
    raise exception 'demo onboarding intent caller mismatch'
      using errcode = 'insufficient_privilege';
  end if;

  select * into v_intent
  from public.demo_onboarding_intents
  where user_id = p_user_id
  for update;
  if not found then
    return;
  end if;

  if v_intent.account_id is null then
    if not p_allow_new_account then
      raise exception 'demo onboarding intent must link only to a fresh household'
        using errcode = 'check_violation';
    end if;
    update public.demo_onboarding_intents
    set account_id = p_account_id, updated_at = now()
    where user_id = p_user_id;
  elsif v_intent.account_id <> p_account_id then
    raise exception 'demo onboarding intent account mismatch'
      using errcode = 'unique_violation';
  end if;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."account_is_disposable"("p_account_id" bigint) RETURNS boolean
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  -- Whether an account holds nothing that must outlive it. This is the ONE
  -- data fence behind both halves of the no-orphan invariant: guard_persona_
  -- removal() refuses to archive an account's last active membership unless
  -- this returns true, and dispose_orphaned_account() refuses to delete
  -- unless it does. Sharing the predicate is what makes "delete it, or leave
  -- it reachable" total -- two separately-maintained lists would drift and
  -- leave a state that is neither disposable nor removable.
  --
  -- It is deliberately STRICTER than account_has_domain_data() (which this
  -- calls): that one asks "would a person lose work", which is the right
  -- question for a warning and the wrong one for a DELETE. Every table below
  -- either cascades from accounts -- and so would be destroyed silently -- or
  -- is a cross-account edge whose other side would be left dangling.
  --
  -- Coverage is not maintained by hand: official_demo_account_orphan.sql
  -- derives every account-scoped base table from the catalog and fails if one
  -- is not named in this function's source. A table that deliberately does
  -- NOT block is named here in prose instead, with its reason:
  --   * account_members   -- only ARCHIVED rows remain by the time this is
  --                          consulted; dispose_orphaned_account() deletes them.
  --   * member_state      -- `on delete set null`; dispose repoints it first.
  --   * demo_onboarding_intents -- cascades, so dispose NULLs its account_id
  --                          first to keep the caller's retry state alive.
  --   * demo_clear_receipts -- carries no FK by design; the historical
  --                          root_account_id is the whole point of the ledger.
  --   * demo_run_member_state -- run-scoped and `set null`; a live run is
  --                          already blocked by demo_runs/demo_run_accounts.
  select not (
       public.account_has_domain_data(p_account_id)
    -- Billing and AI entitlement. `subscription` is the server-authoritative
    -- record (accounts.plan is a decoy) -- losing it silently is unacceptable.
    or exists (select 1 from public.subscription where account_id = p_account_id)
    or exists (select 1 from public.ai_usage where account_id = p_account_id)
    or exists (select 1 from public.ai_parse_attempts where account_id = p_account_id)
    or exists (select 1 from public.ai_reread_attempts where account_id = p_account_id)
    or exists (select 1 from public.stripe_events where account_id = p_account_id)
    or exists (select 1 from public.analytics_events where account_id = p_account_id)
    or exists (select 1 from public.account_deletion_requests where account_id = p_account_id)
    -- Content and marketplace surfaces account_has_domain_data does not ask about.
    or exists (select 1 from public.listings where account_id = p_account_id)
    or exists (select 1 from public.listing_withdrawal_locks where account_id = p_account_id)
    or exists (select 1 from public.invites where account_id = p_account_id)
    or exists (select 1 from public.entity_files where account_id = p_account_id)
    or exists (select 1 from public.medical_notes where account_id = p_account_id)
    or exists (select 1 from public.resume_photos where account_id = p_account_id)
    or exists (select 1 from public.single_preferences where account_id = p_account_id)
    or exists (select 1 from public.single_notes where account_id = p_account_id)
    or exists (select 1 from public.share_links where account_id = p_account_id)
    or exists (select 1 from public.trusted_senders where account_id = p_account_id)
    -- Discussion. Private parent-to-parent messages are the most sensitive
    -- rows in the product; they must never be a cascade casualty.
    or exists (select 1 from public.messages where account_id = p_account_id)
    or exists (select 1 from public.threads where account_id = p_account_id)
    or exists (select 1 from public.thread_participants where account_id = p_account_id)
    or exists (select 1 from public.message_notifications where account_id = p_account_id)
    or exists (select 1 from public.task_notifications where account_id = p_account_id)
    -- Cross-account edges: deleting this side would strand the other.
    or exists (
      select 1 from public.connections
      where household_account_id = p_account_id or shadchanus_account_id = p_account_id
    )
    or exists (
      select 1 from public.connection_invites
      where inviter_account_id = p_account_id or accepted_by_account_id = p_account_id
    )
    or exists (
      select 1 from public.child_grants
      where proposer_account_id = p_account_id or grantee_account_id = p_account_id
    )
    -- A live demo lifecycle owns this account's cleanup; never race it.
    or exists (select 1 from public.demo_runs where root_account_id = p_account_id)
    or exists (select 1 from public.demo_run_accounts where account_id = p_account_id)
    or exists (select 1 from public.demo_run_ingest_claims where account_id = p_account_id)
    or exists (select 1 from public.storage_purge_queue where account_id = p_account_id)
    -- Uploaded bytes. Deleting the row would leave the object unreferenced
    -- and unreachable, which is a leak in the other direction.
    or exists (
      select 1 from storage.objects
      where bucket_id in ('documents', 'entity-files', 'attachments')
        and (name = p_account_id::text or name like p_account_id::text || '/%')
    )
  );
$$;

CREATE OR REPLACE FUNCTION "public"."create_account_with_owner"(
  "p_name" "text",
  "p_kind" "text",
  "p_user_id" "uuid",
  "p_role" "text" DEFAULT 'parent_admin'::"text"
) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_membership_id bigint;
begin
  -- The atomic way for a service-role caller to create an account.
  --
  -- assert_account_not_orphaned() rejects a COMMITTED account with no active
  -- membership, and PostgREST gives a REST client one transaction per
  -- request -- so `insert accounts` followed by `insert account_members` is
  -- two commits and the first one is an orphan. That is not a technicality:
  -- if the second request never lands (a crash, a dropped connection, a bug
  -- in between) the account is stranded forever, which is the exact defect
  -- the invariant exists to prevent.
  --
  -- An invariant that forbids a state must come with a way to reach the good
  -- one, or it just makes a legitimate operation impossible. This is that
  -- way: one statement, one transaction, both rows or neither.
  --
  -- In-product account creation does NOT go through here -- add_persona()
  -- and create_demo_companion_context() are already single SQL transactions
  -- -- so this is for service-role callers (ops tooling, e2e fixtures) that
  -- can only speak REST.
  if p_user_id is null then
    raise exception 'create_account_with_owner requires an owner'
      using errcode = 'check_violation';
  end if;

  insert into public.accounts (name, kind)
  values (p_name, coalesce(p_kind, 'household'))
  returning id into v_account_id;

  insert into public.account_members (account_id, user_id, role, status)
  values (v_account_id, p_user_id, p_role, 'active')
  returning id into v_membership_id;

  return jsonb_build_object(
    'account_id', v_account_id,
    'membership_id', v_membership_id
  );
end;
$$;

CREATE OR REPLACE FUNCTION "public"."dispose_orphaned_account"("p_account_id" bigint) RETURNS boolean
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_exists boolean;
begin
  -- Deletes an account that no longer has any live member. This is the
  -- "delete it" half of the invariant assert_account_not_orphaned() enforces;
  -- the other half is that a caller which gets `false` back must leave the
  -- account reachable instead. It is never correct to call this and ignore
  -- the result.
  if p_account_id is null then
    return false;
  end if;

  select true into v_exists
  from public.accounts where id = p_account_id;
  if not found then
    -- Already gone (a concurrent lifecycle finished first). The invariant
    -- holds, so this is success, not failure.
    return true;
  end if;

  if exists (
    select 1 from public.account_members
    where account_id = p_account_id and status = 'active'
  ) then
    return false;
  end if;

  if not public.account_is_disposable(p_account_id) then
    return false;
  end if;

  -- The same queue/object fence used by delete_account_data(). This path is
  -- service_role-only but is still an account deletion path, so it must not
  -- erase a pending prefix sweep or race a Storage upload.
  if not public.account_storage_cleanup_fence(p_account_id) then
    return false;
  end if;

  -- Take the account row only after the parent-first storage fence. Recheck
  -- existence because another lifecycle may have completed while unfenced.
  select true into v_exists
  from public.accounts where id = p_account_id
  for update;
  if not found then
    return true;
  end if;

  -- Release the two references that must survive the account rather than
  -- cascade with it. member_state would be SET NULL anyway; the intent would
  -- be DELETED, taking the caller's retry state and attempts counter with it
  -- (measured -- prepare_demo_onboarding then returned state=null).
  update public.member_state
  set active_account_id = null, updated_at = now()
  where active_account_id = p_account_id;

  update public.demo_onboarding_intents
  set account_id = null, updated_at = now()
  where account_id = p_account_id;

  delete from public.account_members where account_id = p_account_id;
  delete from public.accounts where id = p_account_id;
  return true;
end;
$$;

-- Story 14.2: the authenticated account-deletion path used by
-- DeleteDataDialog. The caller's account and authority are derived from the
-- session; the account id and user id in the request are consistency checks,
-- not authorization inputs.
CREATE OR REPLACE FUNCTION "public"."delete_account_data"(
  "p_account_id" bigint,
  "p_requested_by_auth_uid" uuid,
  "p_include_export" boolean DEFAULT false
) RETURNS jsonb
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_user_id uuid := auth.uid();
  v_context_id bigint;
  v_demo boolean;
  v_export jsonb;
  v_deleted_account_id bigint;
begin
  if v_user_id is null then
    raise exception 'delete_account_data requires an authenticated caller'
      using errcode = 'insufficient_privilege';
  end if;

  if p_requested_by_auth_uid is distinct from v_user_id then
    raise exception 'delete_account_data caller mismatch'
      using errcode = 'insufficient_privilege';
  end if;

  v_context_id := public.current_context_id();
  if v_context_id is distinct from p_account_id then
    raise exception 'delete_account_data account mismatch'
      using errcode = 'insufficient_privilege';
  end if;

  if not exists (
    select 1
    from public.account_members am
    where am.account_id = p_account_id
      and am.user_id = v_user_id
      and am.status = 'active'
      and am.role in ('parent_admin', 'self_manager')
  ) then
    raise exception 'only an active account owner may delete account data'
      using errcode = 'insufficient_privilege';
  end if;

  select a.demo into v_demo
  from public.accounts a
  where a.id = p_account_id;
  if not found then
    raise exception 'account not found for deletion: %', p_account_id
      using errcode = 'P0002';
  end if;
  if v_demo then
    raise exception 'demo accounts must be cleared through the demo lifecycle'
      using errcode = 'check_violation';
  end if;

  if not public.account_storage_cleanup_fence(p_account_id) then
    raise exception 'account has pending Storage cleanup; drain it before deletion'
      using errcode = 'check_violation';
  end if;

  -- Take the account row only after the parent-first storage fence, then
  -- recheck its existence/demo state before deleting account-owned rows.
  select a.demo into v_demo
  from public.accounts a
  where a.id = p_account_id
  for update;
  if not found then
    raise exception 'account disappeared during deletion: %', p_account_id
      using errcode = 'serialization_failure';
  end if;
  if v_demo then
    raise exception 'demo accounts must be cleared through the demo lifecycle'
      using errcode = 'check_violation';
  end if;

  if p_include_export then
    v_export := public.export_full_account_bundle();
  end if;

  if exists (
    select 1
    from storage.objects
    where bucket_id in ('documents', 'entity-files', 'attachments')
      and (name = p_account_id::text or name like p_account_id::text || '/%')
  ) then
    raise exception 'account has storage objects; remove them through the Storage API before deletion'
      using errcode = 'check_violation';
  end if;

  delete from public.child_grants
  where proposer_account_id = p_account_id
     or grantee_account_id = p_account_id;

  delete from public.connection_invites
  where inviter_account_id = p_account_id
     or accepted_by_account_id = p_account_id;

  delete from public.connections
  where household_account_id = p_account_id
     or shadchanus_account_id = p_account_id;

  delete from public.stripe_events
  where account_id = p_account_id;

  delete from public.accounts
  where id = p_account_id
  returning id into v_deleted_account_id;

  if not found then
    raise exception 'account disappeared during deletion: %', p_account_id
      using errcode = 'serialization_failure';
  end if;

  return jsonb_build_object(
    'status', 'completed',
    'deleted_account_id', v_deleted_account_id,
    'export', v_export
  );
end;
$$;

CREATE OR REPLACE FUNCTION "public"."assert_account_not_orphaned"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_ids bigint[];
  v_account_id bigint;
  v_account public.accounts;
begin
  -- SECURITY DEFINER because `accounts` and `account_members` are both
  -- FORCE row level security. A guard that reads its subject through the
  -- invoker's RLS can be blinded by it: rows it cannot see look like rows
  -- that do not exist, so a hidden active membership reads as an orphan
  -- (false abort) and a hidden account reads as already-deleted (silent
  -- non-enforcement). Not reachable today -- `authenticated` holds no DML
  -- grant on account_members at all, so every membership write already
  -- arrives inside a SECURITY DEFINER function running as the owner
  -- (measured: a direct UPDATE as `authenticated` returns 42501) -- but the
  -- invariant must not quietly depend on that staying true. This function
  -- returns only NULL or an exception, so it exposes nothing.
  --
  -- The no-orphan invariant, enforced by the database rather than by every
  -- caller remembering to. An account with no active membership is
  -- unreachable forever: my_contexts() and current_context_id() both require
  -- status = 'active', so nobody -- not even the person who created it -- can
  -- ever see it again. Three separate functions used to leave one behind on
  -- every demo -> clear cycle, and the leak was invisible because each looked
  -- locally correct.
  --
  -- DEFERRED to commit on purpose: an account is legitimately memberless for
  -- part of a transaction (add_persona inserts the account, then the
  -- membership). Only the committed state has to satisfy the invariant.
  --
  -- `demo is true` is exempt, and that exemption is what makes this safe to
  -- apply everywhere: a demo graph is half-built during seeding and half-torn-
  -- down during clearing, across MANY transactions, and its own run manifest
  -- owns that cleanup. The flag is released in the same transaction that
  -- finalizes a clear -- which is precisely the transition that used to leak,
  -- so the exemption lifts exactly where the enforcement is needed.
  -- Resolved with branches, not a CASE over `old`/`new`: plpgsql resolves
  -- record field references when it plans the expression, so a single
  -- expression naming `old.account_id` fails with 42703 on the `accounts`
  -- trigger, where OLD is an accounts row. Measured, not theorised.
  if tg_table_name = 'accounts' then
    v_account_ids := array[new.id];
  elsif tg_op = 'DELETE' then
    v_account_ids := array[old.account_id];
  else
    -- An UPDATE that re-points a membership can orphan the account it LEFT,
    -- so both sides are checked even though enforce_household_scope() makes
    -- that move impossible today.
    v_account_ids := array[old.account_id, new.account_id];
  end if;

  foreach v_account_id in array v_account_ids loop
    if v_account_id is not null then
      select * into v_account from public.accounts where id = v_account_id;
      -- Not found: deleted later in the same transaction, which is the
      -- strongest possible form of "not orphaned".
      if found
         and not v_account.demo
         -- ...and no live demo run owns it. A seed builds its companion
         -- contexts across MANY transactions -- create_demo_companion_context()
         -- commits the account, and the synthetic actors' memberships are
         -- inserted afterwards -- so the manifest, not the membership, is what
         -- proves the account is accounted for while a run is in flight. This
         -- is not a loophole: the exemption is claimable only while a
         -- demo_runs row exists, and finalize_demo_clear() DELETES that row in
         -- the same transaction it must leave clean, so the invariant applies
         -- to exactly the commit that used to leak.
         and not exists (
           select 1
           from public.demo_run_accounts dra
           join public.demo_runs dr on dr.id = dra.run_id
           where dra.account_id = v_account_id
             and dr.status in ('seeding', 'active', 'clearing', 'failed')
         )
         and not exists (
        select 1 from public.account_members
        where account_id = v_account_id and status = 'active'
      ) then
        raise exception
          'account % would be orphaned: it has no active membership and would be unreachable forever. Delete it with dispose_orphaned_account(), or leave a membership active.',
          v_account_id
          using errcode = 'check_violation';
      end if;
    end if;
  end loop;
  return null;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."discard_completed_demo_onboarding_root"() RETURNS boolean
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_user_id uuid := auth.uid();
  v_intent public.demo_onboarding_intents;
  v_account_id bigint;
begin
  -- A release clear RETAINS the root household and archives its bootstrap
  -- membership (clear_demo / release_persona, "Restore only a live
  -- membership"). prepare_demo_onboarding then treats a caller with no live
  -- membership as a first run again and nulls the intent's account_id, so
  -- add_persona builds a NEW root -- and the previous one survives forever as
  -- a household nobody can reach: my_contexts() requires an ACTIVE membership.
  -- Every demo -> clear -> demo cycle stranded one more. This deletes that
  -- husk at the moment the retry starts, which is the only point where it is
  -- provably finished with.
  --
  -- The account is `demo = false` by then (the release flipped it), so the
  -- demo write-barrier triggers do NOT protect it and this function's own
  -- proofs are the whole fence. It therefore refuses unless the account is the
  -- one THIS caller's own onboarding intent recorded, carries no run of any
  -- status, has no membership that is either live or somebody else's, is
  -- nobody's active context, is claimed by no other intent, and passes
  -- demo_assert_empty_account -- which also covers the cross-account
  -- connection/invite/grant edges and storage. Anything short of all of that
  -- returns false and the husk is left alone; cleanup must never be the reason
  -- a customer cannot retry.
  if v_user_id is null then
    raise exception 'discard_completed_demo_onboarding_root requires an authenticated caller'
      using errcode = 'insufficient_privilege';
  end if;

  select * into v_intent
  from public.demo_onboarding_intents
  where user_id = v_user_id and state = 'completed'
  for update;
  if not found or v_intent.account_id is null then
    return false;
  end if;
  v_account_id := v_intent.account_id;

  -- Only ever at a genuine retry: a caller still holding a live membership is
  -- an established customer, not somebody restarting onboarding.
  if exists (
    select 1 from public.account_members
    where user_id = v_user_id and status = 'active'
  ) then
    return false;
  end if;

  if not exists (
    select 1 from public.accounts
    where id = v_account_id and kind = 'household'
  ) then
    return false;
  end if;

  -- Every surviving membership must be this caller's own archived one. A live
  -- membership, or any membership belonging to somebody else (or orphaned to
  -- NULL by an Auth deletion), disqualifies the account.
  if exists (
    select 1 from public.account_members
    where account_id = v_account_id
      and (status <> 'archived' or user_id is distinct from v_user_id)
  ) then
    return false;
  end if;

  -- Nobody else may be relying on this account -- neither as the subject of
  -- their own onboarding intent nor as the root named by their clear receipt.
  if exists (
    select 1 from public.demo_onboarding_intents
    where account_id = v_account_id and user_id <> v_user_id
  ) or exists (
    select 1 from public.demo_clear_receipts
    where root_account_id = v_account_id and user_id <> v_user_id
  ) then
    return false;
  end if;

  -- Everything above is about THIS CALLER's claim on the account, which the
  -- generic disposer cannot know. The data fence, the live-run check and the
  -- deletion itself belong to dispose_orphaned_account(), which every other
  -- orphan site also uses -- one mechanism, not two (see
  -- .claude/rules/parallel-ownership.md on two mechanisms solving one problem).
  if not public.dispose_orphaned_account(v_account_id) then
    return false;
  end if;

  delete from public.demo_clear_receipts
  where user_id = v_user_id and root_account_id = v_account_id;
  return true;
end;
$$;
CREATE OR REPLACE FUNCTION "public"."prepare_demo_onboarding"() RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_user_id uuid := auth.uid();
  v_intent public.demo_onboarding_intents;
begin
  if v_user_id is null then
    raise exception 'prepare_demo_onboarding requires an authenticated caller'
      using errcode = 'insufficient_privilege';
  end if;

  -- A release completion receipt is a one-shot retry proof, not a new
  -- onboarding identity. Starting onboarding again retires it atomically.
  delete from public.demo_clear_receipts where user_id = v_user_id;

  select * into v_intent
  from public.demo_onboarding_intents
  where user_id = v_user_id
  for update;
  if found then
    if v_intent.state in ('pending', 'failed') and v_intent.account_id is not null then
      -- Never clear an active/successful run here.  This proof-bound helper
      -- only releases an empty orphan whose ownership is already recorded by
      -- this exact onboarding intent.
      perform public.release_demo_orphan_for_onboarding();
      select * into v_intent
      from public.demo_onboarding_intents
      where user_id = v_user_id;
    end if;
    if v_intent.state = 'completed' and not exists (
      select 1 from public.account_members
      where user_id = v_user_id and status = 'active'
    ) then
      -- Nulling account_id below makes add_persona build a NEW root, so the
      -- retained one is about to become unreachable. Discard it here, while
      -- the intent still names it and its emptiness can still be proven.
      -- Fail-open: a husk left behind is untidy, a blocked retry is a broken
      -- product.
      begin
        perform public.discard_completed_demo_onboarding_root();
      exception when others then
        null;
      end;
      update public.demo_onboarding_intents
      set state = 'pending', account_id = null, demo_run_id = null,
          last_error = null, attempts = attempts + 1, updated_at = now()
      where user_id = v_user_id
      returning * into v_intent;
    end if;
    return jsonb_build_object(
      'state', v_intent.state,
      'account_id', v_intent.account_id,
      'attempts', v_intent.attempts
    );
  end if;

  -- A caller with any live context/persona is an established customer unless
  -- this exact durable intent already exists. Never manufacture a seed intent
  -- for an established account merely because its tables happen to be empty.
  if exists (
    select 1 from public.account_members
    where user_id = v_user_id and status = 'active'
  ) or exists (
    select 1
    from public.singles s
    join public.account_members am on am.id = s.member_id
    where am.user_id = v_user_id and am.status = 'active' and s.status = 'active'
  ) then
    raise exception 'demo onboarding is only available to a first-run login'
      using errcode = 'check_violation';
  end if;

  insert into public.demo_onboarding_intents (user_id, state, attempts)
  values (v_user_id, 'pending', 1)
  returning * into v_intent;

  return jsonb_build_object(
    'state', v_intent.state,
    'account_id', v_intent.account_id,
    'attempts', v_intent.attempts
  );
end;
$$;

CREATE OR REPLACE FUNCTION "public"."get_demo_release_receipt"("p_user_id" uuid) RETURNS "jsonb"
    LANGUAGE "sql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select jsonb_build_object(
    'root_account_id', root_account_id,
    'completed_at', completed_at,
    'release_demo', release_demo
  )
  from public.demo_clear_receipts
  where user_id = p_user_id and release_demo is true
    and not exists (
      select 1 from public.demo_runs dr
      where dr.root_account_id = demo_clear_receipts.root_account_id
        and dr.status in ('seeding', 'active', 'clearing', 'failed')
    )
    -- The root is now DELETED by a release clear, so "the account still
    -- exists and is no longer flagged demo" can no longer be the proof that
    -- the clear completed -- its absence is a strictly stronger one. Accept
    -- either: gone, or present and released. Without this, a lost clear
    -- response could never be answered from the ledger and the retry would
    -- report failure for a clear that had in fact succeeded.
    and not exists (
      select 1 from public.accounts a
      where a.id = demo_clear_receipts.root_account_id and a.demo is true
    )
    and not exists (
      select 1 from public.account_members am
      where am.account_id = demo_clear_receipts.root_account_id
        and am.user_id = p_user_id and am.status = 'active'
    )
  order by completed_at desc
  limit 1;
$$;

CREATE OR REPLACE FUNCTION "public"."cancel_demo_onboarding"() RETURNS void
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_intent public.demo_onboarding_intents;
  v_demo_account boolean;
  v_released boolean;
begin
  if auth.uid() is null then
    raise exception 'cancel_demo_onboarding requires an authenticated caller'
      using errcode = 'insufficient_privilege';
  end if;

  select * into v_intent
  from public.demo_onboarding_intents
  where user_id = auth.uid() and state in ('pending', 'failed')
  for update;
  if not found then
    return;
  end if;

  -- A linked demo account is not disposable merely because the browser has
  -- chosen the ordinary onboarding path. Release it only through the exact
  -- orphan proof; if any run, membership, or data remains, retain the intent
  -- so refresh/retry still has a cleanup handle.
  if v_intent.account_id is not null then
    select exists (
      select 1 from public.accounts
      where id = v_intent.account_id and demo is true
    ) into v_demo_account;
    if v_demo_account then
      v_released := public.release_demo_orphan_for_onboarding();
      if not v_released then
        return;
      end if;
    end if;
  end if;

  delete from public.demo_onboarding_intents
  where user_id = auth.uid() and state in ('pending', 'failed');
end;
$$;

-- Proof-bound recovery for the only safe no-run/demo=true onboarding dead
-- end: the caller must own the exact durable onboarding intent, be the sole
-- active member of an empty household, and have no live lifecycle run.
CREATE OR REPLACE FUNCTION "public"."release_demo_orphan_for_onboarding"() RETURNS boolean
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_user_id uuid := auth.uid();
  v_intent public.demo_onboarding_intents;
  v_account_id bigint;
  v_member_id bigint;
  v_member_count integer;
begin
  if v_user_id is null then
    raise exception 'release_demo_orphan_for_onboarding requires an authenticated caller'
      using errcode = 'insufficient_privilege';
  end if;

  select * into v_intent
  from public.demo_onboarding_intents
  where user_id = v_user_id and state in ('pending', 'failed')
  for update;
  if not found or v_intent.account_id is null then
    return false;
  end if;
  v_account_id := v_intent.account_id;

  if exists (
    select 1 from public.demo_runs
    where root_account_id = v_account_id
      and status in ('seeding', 'active', 'clearing', 'failed')
  ) then
    return false;
  end if;
  if not exists (
    select 1 from public.accounts
    where id = v_account_id and kind = 'household' and demo is true
  ) then
    return false;
  end if;
  select count(*)::integer, min(am.id) into v_member_count, v_member_id
  from public.account_members am
  where am.account_id = v_account_id and am.status = 'active';
  if v_member_id is null or v_member_count <> 1
     or not exists (
       select 1 from public.account_members
       where id = v_member_id and user_id = v_user_id and role in ('parent_admin', 'self_manager')
     ) then
    return false;
  end if;

  perform public.demo_assert_empty_account(v_account_id);

  -- This used to archive the membership, flip `demo = false` and KEEP the
  -- account. That is precisely how an orphan is made: my_contexts() requires
  -- an ACTIVE membership, so the released household became unreachable to
  -- everyone, forever, on every cancelled onboarding. Delete it instead.
  update public.account_members set status = 'archived' where id = v_member_id;
  update public.member_state
  set active_account_id = null, updated_at = now()
  where user_id = v_user_id and active_account_id = v_account_id;

  if not public.dispose_orphaned_account(v_account_id) then
    -- Something the emptiness assert does not cover is holding the account.
    -- Restore the membership rather than leave it stranded: an account we
    -- cannot delete must stay reachable. Never both.
    update public.account_members set status = 'active' where id = v_member_id;
    return false;
  end if;

  delete from public.demo_clear_receipts
  where user_id = v_user_id and root_account_id = v_account_id;
  return true;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."block_demo_persona_mutation"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
begin
  v_account_id := case when tg_op = 'DELETE' then old.account_id else new.account_id end;
  if auth.uid() is null and public.demo_seed_request_marked() then
    if exists (
      select 1
      from public.demo_run_accounts dra
      join public.demo_runs dr on dr.id = dra.run_id
      where dra.account_id = v_account_id
        and dr.status in ('seeding', 'active', 'clearing', 'failed')
        and not public.demo_seed_service_authorized(v_account_id)
    ) then
      raise exception 'demo persona write is stale or fenced'
        using errcode = 'serialization_failure';
    end if;
    return case when tg_op = 'DELETE' then old else new end;
  end if;
  if auth.uid() is not null and exists (
    select 1
    from public.account_members am
    join public.demo_run_accounts dra on dra.account_id = am.account_id
    join public.demo_runs dr on dr.id = dra.run_id
    where am.user_id = auth.uid()
      and am.status = 'active'
      and dr.status in ('seeding', 'active', 'clearing', 'failed')
  ) then
    raise exception 'persona changes are unavailable while the official demo is active'
      using errcode = 'lock_not_available';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."add_persona"("p_persona" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_user_id uuid := auth.uid();
  v_first_name text;
  v_account_id bigint;
  v_membership_id bigint;
  v_created_household boolean := false;
begin
  -- Review finding #2: fail closed on an unauthenticated caller. Without
  -- this, service_role (which holds EXECUTE for legitimate server-side
  -- callers, e.g. a future edge function) calling add_persona() with no
  -- user JWT would silently insert an accounts/account_members row with
  -- user_id NULL — an orphan tenant nothing can ever reach, not a
  -- cross-tenant leak, but a violation of the fail-closed convention
  -- current_context_id()/set_active_context() already establish.
  if v_user_id is null then
    raise exception 'add_persona requires an authenticated caller'
      using errcode = 'insufficient_privilege';
  end if;

  if p_persona not in ('single', 'parent', 'shadchan') then
    raise exception 'unknown persona: %', p_persona
      using errcode = 'invalid_parameter_value';
  end if;

  if exists (
    select 1
    from public.account_members am
    join public.demo_run_accounts dra on dra.account_id = am.account_id
    join public.demo_runs dr on dr.id = dra.run_id
    where am.user_id = v_user_id
      and am.status = 'active'
      and dr.status in ('seeding', 'active', 'clearing', 'failed')
  ) then
    raise exception 'persona changes are unavailable while the official demo is active'
      using errcode = 'lock_not_available';
  end if;

  select m.first_name into v_first_name
  from public.members m
  where m.user_id = v_user_id;

  if p_persona = 'parent' then
    -- No-op: an active parent_admin membership already exists.
    if exists (
      select 1 from public.account_members
      where user_id = v_user_id and status = 'active' and role = 'parent_admin'
    ) then
      select account_id into v_account_id
      from public.account_members
      where user_id = v_user_id and status = 'active' and role = 'parent_admin'
      order by id limit 1;
      perform public.link_demo_onboarding_intent(v_user_id, v_account_id, false);
      return;
    end if;

    -- Promote an existing self_manager membership in place (never rewrite
    -- account_id — that would trip enforce_household_scope() for no reason,
    -- the household is already valid).
    update public.account_members
      set role = 'parent_admin'
    where id = (
      select id from public.account_members
      where user_id = v_user_id and status = 'active' and role = 'self_manager'
      order by id
      limit 1
    );

    if found then
      select account_id into v_account_id
      from public.account_members
      where user_id = v_user_id and status = 'active' and role = 'parent_admin'
      order by id limit 1;
      perform public.link_demo_onboarding_intent(v_user_id, v_account_id, false);
      return;
    end if;

    -- Otherwise (no memberships at all, or only non-owning ones elsewhere —
    -- e.g. a helper in someone else's household): a fresh household. A
    -- non-owning membership is never promoted — that would hand the caller
    -- admin of a household that is not theirs.
    --
    -- Review finding #4: nullif(v_first_name, 'Pending') closes a dead
    -- fallback. public.members.first_name is NOT NULL DEFAULT 'Pending' and
    -- handle_new_user() always creates the row (01_tables.sql, 02_functions.sql),
    -- so plain `coalesce(v_first_name || '''s Family', 'My Account')` could
    -- never reach its own 'My Account' arm — a signup with no first/given
    -- name in their OAuth metadata got a household literally named
    -- "Pending's Family" instead of the intended placeholder.
    insert into public.accounts (name, kind)
    values (coalesce(nullif(v_first_name, 'Pending') || '''s Family', 'My Account'), 'household')
    returning id into v_account_id;
    v_created_household := true;

    insert into public.account_members (account_id, user_id, role, status)
    values (v_account_id, v_user_id, 'parent_admin', 'active');

    perform public.link_demo_onboarding_intent(v_user_id, v_account_id, v_created_household);

    return;
  end if;

  if p_persona = 'single' then
    -- No-op: a singles row already points at one of the caller's own active
    -- memberships (the invited single, or re-ticking a box already held).
    -- This predicate must match my_personas()'s single-detection exactly.
    -- Story 2.5: `s.status = 'active'` is load-bearing, not decorative —
    -- without it, re-ticking `single` after remove_persona() archived the
    -- caller's own singles row would silently no-op forever (the archived
    -- row still satisfies `s.member_id = am.id`), the exact "add a persona
    -- back" round trip the epic's own example requires.
    if exists (
      select 1
      from public.singles s
      join public.account_members am on am.id = s.member_id
      where am.user_id = v_user_id
        and am.status = 'active'
        and s.status = 'active'
        and (am.role = 'single' or public.is_owning_membership_role(am.role))
    ) then
      return;
    end if;

    -- Attach to an existing OWNING membership if the caller has one (never a
    -- helper's household — see the Dev Notes on why `single` never attaches
    -- to a helper's household).
    select am.id, am.account_id into v_membership_id, v_account_id
    from public.account_members am
    where am.user_id = v_user_id
      and am.status = 'active'
      and public.is_owning_membership_role(am.role)
    order by am.id
    limit 1;

    -- A 2-parent household can never also have a self-managed shidduch
    -- profile: `self_manager` exists specifically for a SINGLE-parent
    -- household where that one parent IS the shidduch candidate. Without
    -- this check, a parent_admin in an existing 2-parent household (reached
    -- via create_invite('parent_admin')/accept_invite() — a real path, not a
    -- hypothetical) could attach their own self-managed singles row here.
    -- Only checked when attaching to an EXISTING owning membership — the
    -- fresh-household branch below is guaranteed exactly one parent by
    -- construction and can never trip this.
    if v_membership_id is not null and (
      select count(*) from public.account_members am2
      where am2.account_id = v_account_id
        and am2.status = 'active'
        and public.is_owning_membership_role(am2.role)
    ) >= 2 then
      raise exception 'a 2-parent household cannot also have a self-managed shidduch profile'
        using errcode = 'check_violation';
    end if;

    if v_membership_id is null then
      insert into public.accounts (name, kind)
      values (coalesce(nullif(v_first_name, 'Pending') || '''s Family', 'My Account'), 'household')
      returning id into v_account_id;

      insert into public.account_members (account_id, user_id, role, status)
      values (v_account_id, v_user_id, 'self_manager', 'active')
      returning id into v_membership_id;
    end if;

    insert into public.singles (account_id, member_id)
    values (v_account_id, v_membership_id);

    return;
  end if;

  if p_persona = 'shadchan' then
    -- No-op: an active shadchan-role membership already exists.
    if exists (
      select 1 from public.account_members
      where user_id = v_user_id and status = 'active' and role = 'shadchan'
    ) then
      return;
    end if;

    insert into public.accounts (kind)
    values ('shadchanus')
    returning id into v_account_id;

    insert into public.account_members (account_id, user_id, role, status)
    values (v_account_id, v_user_id, 'shadchan', 'active');

    return;
  end if;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."add_redt"("p_shidduchim_id" bigint, "p_shadchan_id" bigint DEFAULT NULL::bigint, "p_redt_date" "date" DEFAULT NULL::"date", "p_note" "text" DEFAULT NULL::"text") RETURNS SETOF "public"."shidduchim"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_shidduch_id bigint;
  v_shadchan_archived_at timestamp with time zone;
begin
  v_account_id := public.current_context_id();

  -- Preserve the table RLS denial before taking a locking read. A single can
  -- see this shidduch through its SELECT policy, but cannot lock it; the
  -- explicit denial keeps that authorization contract ahead of the fence.
  if public.current_member_role() = 'single' then
    raise exception 'new row violates row-level security policy for table "redts"'
      using errcode = 'insufficient_privilege';
  end if;

  -- Lifecycle writers use one parent-first order: parent rows, account
  -- advisory lock, then the shadchan row and child rows.
  select s.id into v_shidduch_id
  from public.shidduchim s
  where s.id = p_shidduchim_id
    and s.account_id = v_account_id
  for share;

  if not found then
    raise exception 'shidduch % not found in current account', p_shidduchim_id;
  end if;

  perform public.account_storage_lock(v_account_id);

  if p_shadchan_id is not null then
    select s.archived_at into v_shadchan_archived_at
    from public.shadchanim s
    where s.id = p_shadchan_id
      and s.account_id = v_account_id
    for share;

    if not found or v_shadchan_archived_at is not null then
      raise exception 'shadchan % not found in current account', p_shadchan_id;
    end if;
  end if;

  insert into public.redts (account_id, shidduchim_id, shadchan_id, redt_date, note)
  values (v_account_id, p_shidduchim_id, p_shadchan_id, coalesce(p_redt_date, current_date), p_note);

  return query select * from public.shidduch_row(p_shidduchim_id);
end;
$$;

CREATE OR REPLACE FUNCTION "public"."add_resume_file"("p_path" "text", "p_filename" "text", "p_mime_type" "text", "p_size" bigint, "p_shidduchim_id" bigint DEFAULT NULL::bigint, "p_single_id" bigint DEFAULT NULL::bigint, "p_source_inbox_item_id" bigint DEFAULT NULL::bigint, "p_source_inbox_attachment_path" "text" DEFAULT NULL::"text") RETURNS SETOF "public"."resumes"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_parent_id bigint;
  v_entry jsonb;
  v_source_attachment jsonb;
begin
  v_account_id := public.current_context_id();
  if public.current_member_role() not in ('parent_admin', 'self_manager') then
    raise exception 'new row violates row-level security policy for table "resumes"'
      using errcode = 'insufficient_privilege';
  end if;

  -- Global storage-writer order is parent shidduch -> advisory fence ->
  -- resume/source rows. Parent rows are locked before the shared fence.
  if p_shidduchim_id is not null then
    select s.id into v_parent_id
    from public.shidduchim s
    where s.id = p_shidduchim_id and s.account_id = v_account_id
    for update;
    perform public.account_storage_lock(v_account_id);
    if v_parent_id is null then
      raise exception 'shidduch % not found in current account', p_shidduchim_id;
    end if;
    if exists (
      select 1 from public.deleted_shidduch_tombstones t
      where t.account_id = v_account_id and t.shidduch_id = p_shidduchim_id
    ) then
      raise exception 'shidduch % is deleted', p_shidduchim_id
        using errcode = 'foreign_key_violation';
    end if;
  end if;

  if (p_shidduchim_id is not null) = (p_single_id is not null) then
    raise exception 'exactly one of p_shidduchim_id/p_single_id must be provided';
  end if;

  if p_size < 0 then
    raise exception 'resume file size must not be negative';
  end if;
  if p_source_inbox_item_id is null and (
       p_size > 8 * 1024 * 1024
       or lower(coalesce(p_mime_type, '')) not in (
         'application/pdf',
         'application/msword',
         'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
         'image/jpeg',
         'image/png'
       )
       or lower(coalesce(p_filename, '')) !~ '\.(pdf|doc|docx|jpe?g|png)$'
     ) then
    raise exception 'resume file must be a PDF, Word, JPEG, or PNG no larger than 8 MiB'
      using errcode = 'check_violation';
  end if;

  if (p_source_inbox_item_id is null) <> (p_source_inbox_attachment_path is null) then
    raise exception 'source Inbox provenance must be provided together';
  end if;

  if p_source_inbox_item_id is not null then
    if public.current_member_role() is null or public.current_member_role() = 'single' then
      raise exception 'resume attachment is not available to this role';
    end if;

    select attachment
      into v_source_attachment
      from public.inbox_items i,
           jsonb_array_elements(coalesce(i.attachments, '[]'::jsonb)) attachment
     where i.id = p_source_inbox_item_id
       and i.account_id = v_account_id
       and i.status = 'unresolved'
       and attachment->>'path' = p_source_inbox_attachment_path
     limit 1
     for share;

    if v_source_attachment is null then
      raise exception 'Inbox attachment not found';
    end if;

    if p_source_inbox_attachment_path is null
       or p_source_inbox_attachment_path not like v_account_id::text || '/%' then
      raise exception 'Inbox attachment is outside the current account';
    end if;

    if nullif(trim(coalesce(v_source_attachment->>'type', '')), '') is not null
       and lower(v_source_attachment->>'type') not in (
         'application/pdf',
         'application/msword',
         'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
       )
       and lower(v_source_attachment->>'type') not like 'image/%' then
      raise exception 'Inbox attachment type is not eligible for a resume';
    end if;

    if nullif(trim(coalesce(v_source_attachment->>'type', '')), '') is null
       and lower(coalesce(v_source_attachment->>'title', '')) !~ '\.(pdf|doc|docx|gif|heic|heif|jpe?g|png|webp)$' then
      raise exception 'Inbox attachment type is not eligible for a resume';
    end if;

    if p_path is null or p_path not like v_account_id::text || '/resumes/%' then
      raise exception 'resume destination is outside the current account';
    end if;
  end if;

  if p_shidduchim_id is not null then
    if not exists (
      select 1 from public.shidduchim s
      where s.id = p_shidduchim_id and s.account_id = v_account_id
    ) then
      raise exception 'shidduch % not found in current account', p_shidduchim_id;
    end if;
  else
    if not exists (
      select 1 from public.singles s
      where s.id = p_single_id and s.account_id = v_account_id
    ) then
      raise exception 'single % not found in current account', p_single_id;
    end if;
  end if;

  v_entry := jsonb_build_object(
    'path', p_path,
    'filename', coalesce(v_source_attachment->>'title', p_filename),
    'uploaded_at', now(),
    'uploaded_by', public.current_member_id(),
    'mime_type', coalesce(v_source_attachment->>'type', p_mime_type),
    'size', p_size
  );

  if p_source_inbox_item_id is not null then
    v_entry := v_entry || jsonb_build_object(
      'source_inbox_item_id', p_source_inbox_item_id,
      'source_inbox_attachment_path', p_source_inbox_attachment_path
    );
  end if;

  if p_shidduchim_id is not null then
    return query
    insert into public.resumes (account_id, shidduchim_id, files)
    values (v_account_id, p_shidduchim_id, jsonb_build_array(v_entry))
    on conflict (shidduchim_id) where shidduchim_id is not null do update
      set files = case
        when p_source_inbox_item_id is not null and exists (
          select 1
            from jsonb_array_elements(coalesce(public.resumes.files, '[]'::jsonb)) existing_file
           where existing_file->>'source_inbox_item_id' = p_source_inbox_item_id::text
             and existing_file->>'source_inbox_attachment_path' = p_source_inbox_attachment_path
        ) then public.resumes.files
        else coalesce(public.resumes.files, '[]'::jsonb) || jsonb_build_array(v_entry)
      end
    returning *;
  else
    return query
    insert into public.resumes (account_id, single_id, files)
    values (v_account_id, p_single_id, jsonb_build_array(v_entry))
    on conflict (single_id) where single_id is not null do update
      set files = case
        when p_source_inbox_item_id is not null and exists (
          select 1
            from jsonb_array_elements(coalesce(public.resumes.files, '[]'::jsonb)) existing_file
           where existing_file->>'source_inbox_item_id' = p_source_inbox_item_id::text
             and existing_file->>'source_inbox_attachment_path' = p_source_inbox_attachment_path
        ) then public.resumes.files
        else coalesce(public.resumes.files, '[]'::jsonb) || jsonb_build_array(v_entry)
      end
    returning *;
  end if;
end;
$$;

drop function if exists public.remove_resume_file(bigint, text);

CREATE OR REPLACE FUNCTION public.remove_resume_file(
  p_resume_id bigint,
  p_path text,
  p_size bigint,
  p_uploaded_at timestamptz,
  p_delete_token text
) RETURNS SETOF public.resumes
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO ''
AS $function$
declare
  v_account_id bigint := public.current_context_id();
  v_parent_id bigint;
  v_single_id bigint;
  v_resume public.resumes;
  v_file jsonb;
  v_files jsonb;
  v_remaining jsonb;
  v_queue public.storage_purge_queue;
  v_target_ordinality bigint;
  v_has_different_identity boolean;
begin
  if v_account_id is null
     or auth.uid() is null
     or public.current_member_role() not in ('parent_admin', 'self_manager') then
    raise exception 'remove_resume_file requires an owning manager'
      using errcode = 'insufficient_privilege';
  end if;

  if p_resume_id is null or p_path is null or p_path = ''
     or p_size is null or p_uploaded_at is null
     or p_delete_token is null
     or p_delete_token !~ '^[0-9a-f]{64}$' then
    raise exception 'resume file not found'
      using errcode = 'P0002';
  end if;

  -- Global storage-writer order is parent row -> advisory fence ->
  -- resume -> purge queue. The queue's opaque token is the server-side claim;
  -- a retry with the same token and exact identity is harmless. A duplicate
  -- path with a different identity removes one entry and leaves a partial
  -- queue claim until the last reference is removed.
  select r.shidduchim_id, r.single_id into v_parent_id, v_single_id
  from public.resumes r
  where r.id = p_resume_id and r.account_id = v_account_id;
  if v_single_id is null then
    -- Keep the shidduchim branch's lock and account checks unchanged.
    select s.id into v_parent_id
    from public.shidduchim s
    where s.account_id = v_account_id
      and exists (
        select 1
        from public.resumes r
        where r.id = p_resume_id
          and r.account_id = v_account_id
          and r.shidduchim_id = s.id
      )
    for update;
    perform public.account_storage_lock(v_account_id);
    if v_parent_id is null then
      raise exception 'resume not found'
        using errcode = 'P0002';
    end if;
  else
    select s.id into v_single_id
    from public.singles s
    where s.id = v_single_id and s.account_id = v_account_id
    for update;
    perform public.account_storage_lock(v_account_id);
    if v_single_id is null then
      raise exception 'resume not found'
        using errcode = 'P0002';
    end if;
  end if;
  select r.* into v_resume
  from public.resumes r
  where r.id = p_resume_id
    and r.account_id = v_account_id
    and ((v_single_id is null and r.shidduchim_id = v_parent_id)
      or (v_single_id is not null and r.single_id = v_single_id))
  for update;
  if not found then
    raise exception 'resume not found'
      using errcode = 'P0002';
  end if;

  v_files := case
    when jsonb_typeof(v_resume.files) = 'array' then v_resume.files
    else '[]'::jsonb
  end;
  select q.* into v_queue
  from public.storage_purge_queue q
  where q.account_id = v_account_id
    and q.kind = 'object'
    and q.bucket = 'documents'
    and q.storage_path = p_path
    and q.resume_id = v_resume.id
  for update;

  -- A token retry is idempotent only for the exact resume/file identity. This
  -- is the final arbiter for tabs whose local claim lease expires in flight.
  if found and v_queue.delete_token = p_delete_token then
    if v_queue.file_size is distinct from p_size
       or v_queue.file_uploaded_at is distinct from p_uploaded_at then
      raise exception 'resume delete token identity mismatch'
        using errcode = 'serialization_failure';
    end if;
    return next v_resume;
    return;
  end if;

  select f.value, f.ordinality into v_file, v_target_ordinality
  from jsonb_array_elements(v_files) with ordinality f(value, ordinality)
  where f.value->>'path' = p_path
    and (f.value->>'size')::bigint is not distinct from p_size
    and (f.value->>'uploaded_at')::timestamptz is not distinct from p_uploaded_at
  order by f.ordinality
  limit 1;

  if v_queue.id is not null and not v_queue.resume_file_partial
     and v_file is not null then
    raise exception 'resume file changed'
      using errcode = 'serialization_failure';
  end if;

  if v_file is null then
    if exists (
      select 1
      from jsonb_array_elements(v_files) f(value)
      where f.value->>'path' = p_path
    ) then
      raise exception 'resume file changed'
        using errcode = 'serialization_failure';
    end if;
    if v_queue.id is not null and v_queue.file_size = p_size
       and v_queue.file_uploaded_at = p_uploaded_at
       and not v_queue.resume_file_partial then
      return next v_resume;
      return;
    end if;
    raise exception 'resume file not found'
      using errcode = 'P0002';
  end if;

  if v_queue.id is not null and (
       v_queue.file_size is distinct from p_size
       or v_queue.file_uploaded_at is distinct from p_uploaded_at
     ) and not v_queue.resume_file_partial then
    raise exception 'resume file changed'
      using errcode = 'serialization_failure';
  end if;

  if p_path !~ ('^' || v_account_id::text || '/resumes/' ||
      case when v_single_id is null then v_parent_id::text else 'single-' || v_single_id::text end || '/[^/]+$')
     or p_path ~ '(^|/)(\.\.?)($|/)'
     or p_path ~ '[*?]' then
    raise exception 'resume file path is not removable'
      using errcode = 'check_violation';
  end if;

  if exists (
    select 1
    from public.ai_reread_attempts a
    where a.account_id = v_account_id
      and a.resume_id = v_resume.id
      and (a.file_identity is null or a.file_identity = p_path)
      and a.status = 'in_progress'
      and a.lease_expires_at > now()
  ) then
    raise exception 'Please wait: this resume is being made easy to read.'
      using errcode = '55P03';
  end if;

  select exists (
    select 1
    from jsonb_array_elements(v_files) with ordinality f(value, ordinality)
    where f.value->>'path' = p_path
      and (
        (f.value->>'size')::bigint is distinct from p_size
        or (f.value->>'uploaded_at')::timestamptz is distinct from p_uploaded_at
      )
  ) into v_has_different_identity;

  select coalesce(jsonb_agg(f.value order by f.ordinality), '[]'::jsonb)
    into v_remaining
  from jsonb_array_elements(v_files) with ordinality f(value, ordinality)
  where case
    when v_has_different_identity then f.ordinality <> v_target_ordinality
    else f.value->>'path' is distinct from p_path
  end;

  update public.resumes
  set files = v_remaining
  where id = v_resume.id
  returning * into v_resume;

  if v_has_different_identity then
    if v_queue.id is not null then
      update public.storage_purge_queue
      set file_size = p_size,
          file_uploaded_at = p_uploaded_at,
          delete_token = p_delete_token,
          resume_file_partial = true,
          updated_at = now()
      where id = v_queue.id;
    else
      insert into public.storage_purge_queue (
        account_id, kind, bucket, storage_path, resume_id, file_size,
        file_uploaded_at, delete_token, resume_file_partial
      ) values (
        v_account_id, 'object', 'documents', p_path, v_resume.id, p_size,
        p_uploaded_at, p_delete_token, true
      );
    end if;
    return next v_resume;
    return;
  end if;

  if v_queue.id is not null then
    update public.storage_purge_queue
    set file_size = p_size,
        file_uploaded_at = p_uploaded_at,
        delete_token = p_delete_token,
        resume_file_partial = false,
        updated_at = now()
    where id = v_queue.id;
  else
    insert into public.storage_purge_queue (
      account_id, kind, bucket, storage_path, resume_id, file_size,
      file_uploaded_at, delete_token, resume_file_partial
    ) values (
      v_account_id, 'object', 'documents', p_path, v_resume.id, p_size,
      p_uploaded_at, p_delete_token, false
    );
  end if;
  if not exists (
    select 1
    from public.storage_purge_queue q
    where q.account_id = v_account_id
      and q.kind = 'object'
      and q.bucket = 'documents'
      and q.storage_path = p_path
      and q.resume_id = v_resume.id
      and q.file_size = p_size
      and q.file_uploaded_at = p_uploaded_at
      and q.delete_token = p_delete_token
      and not q.resume_file_partial
  ) then
    raise exception 'resume file cleanup could not be queued'
      using errcode = 'check_violation';
  end if;

  return next v_resume;
  return;
end;
$function$;

CREATE OR REPLACE FUNCTION "public"."add_resume_photo"("p_path" "text", "p_only_if_no_visible_photo" boolean, "p_shidduchim_id" bigint, "p_single_id" bigint, "p_visibility" "text", "p_size" bigint) RETURNS SETOF "public"."resume_photos"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_resume_id bigint;
  v_parent_id bigint;
  v_existing_photo public.resume_photos;
begin
  v_account_id := public.current_context_id();
  if public.current_member_role() not in ('parent_admin', 'self_manager') then
    raise exception 'new row violates row-level security policy for table "resumes"'
      using errcode = 'insufficient_privilege';
  end if;

  if p_size is not null then
    if p_size < 0 or p_size > 8 * 1024 * 1024 then
      raise exception 'picture must be no larger than 8 MiB'
        using errcode = 'check_violation';
    end if;
    if p_path is null
       or p_path !~ ('^' || v_account_id::text
         || '/photos/(shared|private_parent)/(single-)?[0-9]+/[^/]+\.(jpe?g|png)$') then
      raise exception 'picture must be a JPEG or PNG in the current account'
        using errcode = 'check_violation';
    end if;
  end if;

  if (p_shidduchim_id is not null) = (p_single_id is not null) then
    raise exception 'exactly one of p_shidduchim_id/p_single_id must be provided';
  end if;

  if p_shidduchim_id is not null then
    select s.id into v_parent_id
    from public.shidduchim s
    where s.id = p_shidduchim_id and s.account_id = v_account_id
    for update;
    perform public.account_storage_lock(v_account_id);
    if v_parent_id is null then
      raise exception 'shidduch % not found in current account', p_shidduchim_id;
    end if;
    if exists (
      select 1 from public.deleted_shidduch_tombstones t
      where t.account_id = v_account_id and t.shidduch_id = p_shidduchim_id
    ) then
      raise exception 'shidduch % is deleted', p_shidduchim_id
        using errcode = 'foreign_key_violation';
    end if;
    if not exists (
      select 1 from public.shidduchim s
      where s.id = p_shidduchim_id and s.account_id = v_account_id
    ) then
      raise exception 'shidduch % not found in current account', p_shidduchim_id;
    end if;

    insert into public.resumes (account_id, shidduchim_id)
    values (v_account_id, p_shidduchim_id)
    on conflict (shidduchim_id) where shidduchim_id is not null
      do update set shidduchim_id = excluded.shidduchim_id
    returning id into v_resume_id;
  else
    select s.id into v_parent_id
    from public.singles s
    where s.id = p_single_id and s.account_id = v_account_id
    for update;
    if v_parent_id is null then
      raise exception 'single % not found in current account', p_single_id;
    end if;

    insert into public.resumes (account_id, single_id)
    values (v_account_id, p_single_id)
    on conflict (single_id) where single_id is not null
      do update set single_id = excluded.single_id
    returning id into v_resume_id;
  end if;

  if coalesce(p_only_if_no_visible_photo, false) then
    select rp.* into v_existing_photo
    from public.resume_photos rp
    where rp.resume_id = v_resume_id
      and rp.hidden_at is null
    order by rp.uploaded_at asc, rp.id asc
    limit 1;
    if found then
      return next v_existing_photo;
      return;
    end if;
  end if;

  return query
  insert into public.resume_photos (account_id, resume_id, path, visibility)
  values (v_account_id, v_resume_id, p_path, coalesce(p_visibility, 'shared'))
  returning *;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."add_resume_photo"("p_path" "text", "p_shidduchim_id" bigint DEFAULT NULL::bigint, "p_single_id" bigint DEFAULT NULL::bigint, "p_visibility" "text" DEFAULT 'shared'::"text", "p_size" bigint DEFAULT NULL::bigint) RETURNS SETOF "public"."resume_photos"
    LANGUAGE "sql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select *
  from public.add_resume_photo(
    p_path => p_path,
    p_shidduchim_id => p_shidduchim_id,
    p_single_id => p_single_id,
    p_visibility => p_visibility,
    p_size => p_size,
    p_only_if_no_visible_photo => false
  );
$$;

CREATE OR REPLACE FUNCTION "public"."ai_cost_per_active_family"() RETURNS numeric
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_total_cost numeric;
  v_active_accounts bigint;
begin
  select coalesce(sum(cost_usd), 0) into v_total_cost
  from public.ai_usage_meter
  where account_id = public.current_context_id();

  select count(*) into v_active_accounts
  from public.accounts
  where id = public.current_context_id();

  if v_active_accounts = 0 then
    return 0;
  end if;

  return round(v_total_cost / v_active_accounts, 4);
end;
$$;

CREATE OR REPLACE FUNCTION "public"."ai_entitlement"() RETURNS "jsonb"
    LANGUAGE "plpgsql" STABLE
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_plan text := 'free';
  v_status text := 'none';
  v_is_entitled boolean := false;
  v_resumes_limit integer := 0;
  v_resumes_used integer := 0;
  v_period text := to_char(now(), 'YYYY-MM');
begin
  v_account_id := public.current_context_id();
  if v_account_id is null then
    return jsonb_build_object(
      'is_entitled', false,
      'plan', 'free',
      'status', 'none',
      'resumes_used', 0,
      'resumes_limit', 0
    );
  end if;

  select s.plan, s.status
    into v_plan, v_status
  from public.subscription s
  where s.account_id = v_account_id;

  -- Default posture is UNENTITLED: entitlement requires EXACTLY the paid,
  -- currently-active state. 'lapsed' (was paid, now expired) is not entitled —
  -- AI auto-fill pauses, nothing is lost, the free manual path stays.
  v_plan := coalesce(v_plan, 'free');
  v_status := coalesce(v_status, 'none');
  -- ai_resume_limit_for_account() is the one place that formula lives now
  -- (shared with claim_ai_parse_attempt()) — is_entitled is derived from its
  -- answer rather than restating "plan = 'ai' and status = 'active'" here too.
  v_resumes_limit := public.ai_resume_limit_for_account(v_account_id);
  v_is_entitled := (v_resumes_limit > 0);

  select coalesce(u.resumes_parsed, 0)
    into v_resumes_used
  from public.ai_usage u
  where u.account_id = v_account_id and u.period = v_period;

  v_resumes_used := coalesce(v_resumes_used, 0);

  return jsonb_build_object(
    'is_entitled', v_is_entitled,
    'plan', v_plan,
    'status', v_status,
    'resumes_used', v_resumes_used,
    'resumes_limit', v_resumes_limit
  );
end;
$$;

CREATE OR REPLACE FUNCTION "public"."ai_monthly_resume_limit"() RETURNS integer
    LANGUAGE "plpgsql" STABLE
    SET "search_path" TO ''
    AS $$
declare
  v_limit integer;
begin
  select coalesce((config->>'ai_monthly_resume_limit')::integer, 100)
    into v_limit
  from public.configuration
  where id = 1;

  if v_limit is null or v_limit < 0 then
    v_limit := 100;
  end if;

  return v_limit;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."ai_resume_limit_for_account"("p_account_id" bigint) RETURNS integer
    LANGUAGE "plpgsql" STABLE
    SET "search_path" TO ''
    AS $$
declare
  v_plan text;
  v_status text;
begin
  select s.plan, s.status
    into v_plan, v_status
  from public.subscription s
  where s.account_id = p_account_id;

  if coalesce(v_plan, 'free') = 'ai' and coalesce(v_status, 'none') = 'active' then
    return public.ai_monthly_resume_limit();
  end if;

  return 0;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."can_moderate_note"("p_actor_member_id" bigint) RETURNS boolean
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select exists (
      -- the caller wrote it: compare the AUTHOR's membership row on user_id,
      -- never on account_members.id (see Dev Notes "Why authorship joins on user_id")
      select 1
      from public.account_members am
      where am.id = p_actor_member_id
        and am.user_id = auth.uid()
    ) or exists (
      -- or the caller holds an owning role in the context they are active in
      select 1
      from public.account_members am
      where am.user_id = auth.uid()
        and am.account_id = public.current_context_id()
        and am.status = 'active'
        and public.is_owning_membership_role(am.role)
    );
$$;

CREATE OR REPLACE FUNCTION "public"."catch_shidduch"("p_shidduchim_id" bigint) RETURNS "jsonb"
    LANGUAGE "plpgsql" STABLE
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_s public.shidduchim;
  v_suggestions jsonb;
  v_dates jsonb;
  v_name_en_norm text;
  v_name_he_norm text;
  v_name_en_key text;
  v_name_he_key text;
  v_parents_norm text;
  v_seminary_norm text;
  v_location_norm text;
begin
  v_account_id := public.current_context_id();
  if v_account_id is null then
    return jsonb_build_object('has_catch', false, 'suggestions', '[]'::jsonb, 'dates', '[]'::jsonb);
  end if;

  -- shidduch_row() rather than `select * from public.shidduchim`: the same
  -- RLS-filtered row (that function is SECURITY INVOKER), reached without the
  -- SELECT-on-every-column that `select *` demands and `authenticated` no
  -- longer has for close_reason. Nothing below reads v_s.close_reason.
  select * into v_s
  from public.shidduch_row(p_shidduchim_id) s
  where s.account_id = v_account_id;

  if not found then
    raise exception 'shidduch % not found in current account', p_shidduchim_id;
  end if;
  if v_s.archived_at is not null then
    return jsonb_build_object('has_catch', false, 'suggestions', '[]'::jsonb, 'dates', '[]'::jsonb);
  end if;

  -- Prior suggestions: the shared matcher, excluding this very row. Each
  -- candidate is joined back to its single/shadchan so the panel renders the
  -- prior context ("suggested for {single}, via {shadchan}, {state}") in one hop.
  select coalesce(
    jsonb_agg(to_jsonb(cand) order by cand.confidence desc, cand.prior_shidduchim_id asc),
    '[]'::jsonb
  )
  into v_suggestions
  from (
    select
      m.target_id as prior_shidduchim_id,
      m.confidence,
      m.deciding_facts,
      ps.name_en,
      ps.name_he,
      ps.age,
      ps.pipeline_state,
      ps.first_suggested_at,
      ps.redt_date,
      ps.single_id,
      c.first_name_en as single_first_name_en,
      c.first_name_he as single_first_name_he,
      case when sh.archived_at is null then sh.name end as shadchan_name
    from public.match_identity(
      'shidduch',
      v_s.name_en,
      v_s.name_he,
      null,
      nullif(trim(
        coalesce(v_s.father_en, v_s.father_he, '') || ' ' ||
        coalesce(v_s.mother_en, v_s.mother_he, '')
      ), ''),
      coalesce(v_s.seminary_en, v_s.seminary_he),
      coalesce(v_s.shul_en, v_s.shul_he),
      coalesce(v_s.location_en, v_s.location_he),
      p_shidduchim_id
    ) m
      join public.shidduchim ps on ps.id = m.target_id
      left join public.singles c on c.id = ps.single_id
      left join public.shadchanim sh on sh.id = ps.shadchan_id
    where ps.archived_at is null
      and not coalesce(public.shidduch_has_known_halachic_conflict(
      ps.single_id,
      ps.person_gender,
      ps.kohen_status,
      ps.marital_status
    ), false)
  ) cand;

  -- Prior dating (honest, corroborated, never fabricated). date_records is not in
  -- identity_signals, so it is compared directly with the shared normalizers.
  v_name_en_norm := public.normalize_identity_text(v_s.name_en);
  v_name_he_norm := public.normalize_identity_text(v_s.name_he);
  v_name_en_key := public.identity_name_key(v_s.name_en);
  v_name_he_key := public.identity_name_key(v_s.name_he);
  v_parents_norm := public.normalize_identity_text(nullif(trim(
    coalesce(v_s.father_en, v_s.father_he, '') || ' ' ||
    coalesce(v_s.mother_en, v_s.mother_he, '')
  ), ''));
  v_seminary_norm := public.normalize_identity_text(coalesce(v_s.seminary_en, v_s.seminary_he));
  v_location_norm := public.normalize_identity_text(coalesce(v_s.location_en, v_s.location_he));

  select coalesce(
    jsonb_agg(to_jsonb(d) order by d.date_on desc nulls last, d.date_record_id desc),
    '[]'::jsonb
  )
  into v_dates
  from (
    select
      dr.id as date_record_id,
      dr.person_name_en,
      dr.person_name_he,
      dr.date_on,
      dr.outcome,
      dr.single_id,
      c.first_name_en as single_first_name_en
    from public.date_records dr
      left join public.singles c on c.id = dr.single_id
    where dr.account_id = v_account_id
      and (
        (v_name_en_norm is not null and public.normalize_identity_text(dr.person_name_en) = v_name_en_norm)
        or (v_name_he_norm is not null and public.normalize_identity_text(dr.person_name_he) = v_name_he_norm)
        or (v_name_en_key is not null and public.identity_name_key(dr.person_name_en) = v_name_en_key)
        or (v_name_he_key is not null and public.identity_name_key(dr.person_name_he) = v_name_he_key)
      )
      and (
        (v_parents_norm is not null and public.normalize_identity_text(dr.person_parents) = v_parents_norm)
        or (v_seminary_norm is not null and public.normalize_identity_text(dr.person_seminary) = v_seminary_norm)
        or (v_location_norm is not null and public.normalize_identity_text(dr.person_location) = v_location_norm)
      )
  ) d;

  return jsonb_build_object(
    'has_catch', (jsonb_array_length(v_suggestions) > 0 or jsonb_array_length(v_dates) > 0),
    'suggestions', v_suggestions,
    'dates', v_dates
  );
end;
$$;

CREATE OR REPLACE FUNCTION "public"."claim_ai_parse_attempt"("p_account_id" bigint, "p_inbox_item_id" bigint, "p_attachment_path" "text", "p_current_result_schema_version" smallint) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  c_stale_after constant interval := interval '5 minutes';
  -- 3x c_stale_after: comfortably outside any genuinely live request (see
  -- the function comment above), so a row this old can only be abandoned.
  c_reap_after constant interval := interval '15 minutes';
  v_period text := to_char(now(), 'YYYY-MM');
  -- Entitlement-aware, not the raw constant: an unentitled account (no
  -- subscription row, wrong plan, lapsed status) resolves to 0 here, so the
  -- `where v_limit > 0` reservation guard below refuses it outright — the
  -- SAME formula ai_entitlement() uses, never a second copy of it. Findings
  -- 6/7 are exactly about not trusting an earlier, out-of-band entitlement
  -- snapshot for enforcement; deriving it fresh, inside the same atomic
  -- operation that spends the quota, is what makes this fail-closed rather
  -- than merely relying on the Worker's own advisory pre-check.
  v_limit integer := public.ai_resume_limit_for_account(p_account_id);
  v_attempt_id bigint;
  v_generation bigint;
  v_status text;
  v_result jsonb;
  v_result_schema_version smallint;
  v_started_at timestamptz;
  v_new_count integer;
  v_is_fresh_claim boolean := false;
  v_needs_reservation boolean := false;
begin
  -- Opportunistic reaper (Finding 10 closure) — see function comment above
  -- for the full argument. Refunds only THIS account's own OTHER stuck
  -- rows; the key being claimed right now is excluded on purpose.
  with reaped as (
    update public.ai_parse_attempts
       set status = 'failed', result = null, generation = generation + 1
     where account_id = p_account_id
       and status = 'in_progress'
       and started_at < now() - c_reap_after
       and not (inbox_item_id = p_inbox_item_id and attachment_path = p_attachment_path)
    returning period
  ), reaped_counts as (
    select period, count(*) as n from reaped group by period
  )
  update public.ai_usage u
     set resumes_parsed = greatest(u.resumes_parsed - rc.n, 0)
    from reaped_counts rc
   where u.account_id = p_account_id and u.period = rc.period;

  -- Serialize on the unique constraint itself: the first INSERT for this
  -- key wins outright; a genuinely concurrent second INSERT blocks on
  -- Postgres's own conflict handling and then raises unique_violation,
  -- never silently succeeding twice.
  begin
    insert into public.ai_parse_attempts
      (account_id, inbox_item_id, attachment_path, period, status, started_at)
    values
      (p_account_id, p_inbox_item_id, p_attachment_path, v_period, 'in_progress', now())
    returning id, generation into v_attempt_id, v_generation;
    v_is_fresh_claim := true;
    v_needs_reservation := true;
  exception when unique_violation then
    select id, status, result, result_schema_version, started_at, generation
      into v_attempt_id, v_status, v_result, v_result_schema_version, v_started_at, v_generation
    from public.ai_parse_attempts
    where account_id = p_account_id
      and inbox_item_id = p_inbox_item_id
      and attachment_path = p_attachment_path
    for update;

    if v_status = 'completed' and v_result_schema_version >= p_current_result_schema_version then
      return jsonb_build_object(
        'outcome', 'replay', 'attempt_id', v_attempt_id, 'result', v_result,
        'result_schema_version', v_result_schema_version
      );
    elsif v_status = 'completed' then
      -- Stale CONTRACT, not stale time (Finding 12 closure): the cached
      -- result was written under an older response shape than the caller's
      -- own current one. Same free-reclaim treatment as an abandoned
      -- in_progress row below — the account already paid for one
      -- extraction of this document; a re-parse forced by OUR OWN contract
      -- change must not charge it again.
      update public.ai_parse_attempts
         set status = 'in_progress', started_at = now(), result = null, generation = generation + 1
       where id = v_attempt_id
      returning generation into v_generation;
      return jsonb_build_object('outcome', 'claimed', 'attempt_id', v_attempt_id, 'generation', v_generation);
    elsif v_status = 'in_progress' and v_started_at > now() - c_stale_after then
      return jsonb_build_object('outcome', 'conflict', 'attempt_id', v_attempt_id);
    elsif v_status = 'in_progress' then
      -- Stale: the original claim's reservation is still held (never
      -- released), so this resumes the SAME reservation without reserving
      -- a second unit — but it IS a new generation: bumping the fencing
      -- token here is what makes the original (now superseded) holder's
      -- later confirm/release a no-op instead of a race.
      update public.ai_parse_attempts
         set started_at = now(), generation = generation + 1
       where id = v_attempt_id
      returning generation into v_generation;
      return jsonb_build_object('outcome', 'claimed', 'attempt_id', v_attempt_id, 'generation', v_generation);
    else
      -- 'failed': its reservation was already released — needs a fresh
      -- atomic reserve-or-refuse, same as a brand-new key.
      v_needs_reservation := true;
    end if;
  end;

  if v_needs_reservation then
    -- Atomic reserve-or-refuse: the `WHERE v_limit > 0` on the INSERT's
    -- source rows gates the very-first-row-of-the-period case; the
    -- `WHERE resumes_parsed < v_limit` on the UPDATE gates every later
    -- increment. See the function comment above for the concurrency
    -- argument.
    insert into public.ai_usage as u (account_id, period, resumes_parsed)
    select p_account_id, v_period, 1
    where v_limit > 0
    on conflict (account_id, period) do update
      set resumes_parsed = u.resumes_parsed + 1
      where u.resumes_parsed < v_limit
    returning u.resumes_parsed into v_new_count;

    if not found then
      if v_is_fresh_claim then
        -- Undo the claim so this key isn't left permanently wedged by a
        -- reservation that was refused.
        delete from public.ai_parse_attempts where id = v_attempt_id;
      end if;
      -- Reclaim-from-'failed' path: leave the row as 'failed' — nothing
      -- to undo, it already reflects "no reservation held".
      return jsonb_build_object('outcome', 'cap_reached');
    end if;

    if not v_is_fresh_claim then
      -- Reclaim-from-'failed': a brand-new reservation, so — same reasoning
      -- as the stale-reclaim branch above — this is also a new generation.
      update public.ai_parse_attempts
         set status = 'in_progress', started_at = now(), result = null, period = v_period, generation = generation + 1
       where id = v_attempt_id
      returning generation into v_generation;
    end if;
  end if;

  return jsonb_build_object('outcome', 'claimed', 'attempt_id', v_attempt_id, 'generation', v_generation);
end;
$$;

CREATE OR REPLACE FUNCTION "public"."claim_due_task_notifications"("p_limit" integer) RETURNS TABLE("id" bigint, "task_id" bigint, "account_id" bigint, "recipient_email" "text", "task_text" "text", "due_date" timestamp with time zone, "target_type" "text", "target_id" bigint, "attempts" integer, "claimed_at" timestamp with time zone, "simulated" boolean)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_shadchan_id bigint;
begin
  perform public.enqueue_due_task_notifications();

  -- Lifecycle lock order is account advisory fence -> shadchan row lock.
  -- Archive/restore take the same locks before changing either the target or
  -- its reminder rows. Holding the row share lock through this transaction
  -- makes the active-target check below the pre-send linearization point.
  for v_account_id in
    select distinct tn2.account_id
    from public.task_notifications tn2
    where (
      (
        tn2.status = 'pending'
        and (tn2.next_attempt_at is null or tn2.next_attempt_at <= now())
      ) or (
        tn2.status = 'sending'
        and tn2.claimed_at < now() - interval '10 minutes'
      )
    )
      and tn2.simulated is not true
      and not public.demo_scope_is_simulated(tn2.account_id, null)
    order by tn2.account_id
  loop
    perform public.account_storage_lock(v_account_id);
    for v_shadchan_id in
      select distinct t2.target_id
      from public.task_notifications tn2
      join public.tasks t2 on t2.id = tn2.task_id
      where tn2.account_id = v_account_id
        and (
          (
            tn2.status = 'pending'
            and (tn2.next_attempt_at is null or tn2.next_attempt_at <= now())
          ) or (
            tn2.status = 'sending'
            and tn2.claimed_at < now() - interval '10 minutes'
          )
        )
        and tn2.simulated is not true
        and not public.demo_scope_is_simulated(tn2.account_id, null)
        and t2.target_type = 'shadchan'
        and t2.target_id is not null
      order by t2.target_id
    loop
      perform 1
      from public.shadchanim sh
      where sh.id = v_shadchan_id
        and sh.account_id = v_account_id
      for share;
    end loop;
  end loop;

  return query
  with claimed as (
    update public.task_notifications tn
    set status = 'sending', attempts = tn.attempts + 1, claimed_at = now()
    where tn.id in (
      select tn2.id from public.task_notifications tn2
      where (
        (
          tn2.status = 'pending'
          and (tn2.next_attempt_at is null or tn2.next_attempt_at <= now())
        ) or (
          tn2.status = 'sending'
          and tn2.claimed_at < now() - interval '10 minutes'
        )
        )
        and tn2.simulated is not true
        and not public.demo_scope_is_simulated(tn2.account_id, null)
        -- Re-check the target while setting `sending`, under the lifecycle
        -- locks above; a row returned here is active at the send hand-off.
        and (
          not exists (
            select 1
            from public.tasks t2
            where t2.id = tn2.task_id
              and t2.target_type = 'shadchan'
          )
          or exists (
            select 1
            from public.tasks t2
            join public.shadchanim sh on sh.id = t2.target_id
            where t2.id = tn2.task_id
              and t2.target_type = 'shadchan'
              and sh.account_id = t2.account_id
              and sh.archived_at is null
          )
        )
      order by tn2.created_at
      limit p_limit
      for update skip locked
    )
    returning tn.*
  )
  select
    claimed.id,
    claimed.task_id,
    claimed.account_id,
    claimed.recipient_email,
    t.text,
    claimed.due_date,
    t.target_type,
    t.target_id,
    claimed.attempts,
    claimed.claimed_at,
    claimed.simulated
  from claimed
  join public.tasks t on t.id = claimed.task_id;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."claim_message_notifications"("p_limit" integer) RETURNS TABLE("id" bigint, "channel" "text", "recipient_member_id" bigint, "recipient_email" "text", "thread_id" bigint, "message_body" "text", "subject_type" "text", "subject_id" bigint, "push_subscriptions" "jsonb", "simulated" boolean)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  -- Every OUT column above (id, channel, ...) is an implicitly declared
  -- plpgsql variable in scope for the whole function body, so a BARE `id`
  -- inside the query below is ambiguous with the OUT parameter of the same
  -- name — table aliases on every reference (mn/mn2), not just on the final
  -- projection, are required here, not stylistic.
  return query
  with claimed as (
    update public.message_notifications mn
    set status = 'sending', attempts = attempts + 1
    where mn.id in (
      select mn2.id from public.message_notifications mn2
      where mn2.status = 'pending'
        and mn2.simulated is not true
        and not public.demo_scope_is_simulated(mn2.account_id, mn2.connection_id)
      order by mn2.created_at
      limit p_limit
      for update skip locked
    )
    returning mn.*
  )
  select
    claimed.id,
    claimed.channel,
    claimed.recipient_member_id,
    claimed.recipient_email,
    m.thread_id,
    m.body,
    t.subject_type,
    t.subject_id,
    case when claimed.channel = 'push' then (
      select jsonb_agg(jsonb_build_object('endpoint', ps.endpoint, 'p256dh', ps.p256dh, 'auth', ps.auth))
      from public.push_subscriptions ps
      where ps.member_id = claimed.recipient_member_id
    ) else null end,
    claimed.simulated
  from claimed
  join public.messages m on m.id = claimed.message_id
  join public.threads t on t.id = m.thread_id;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."confirm_ai_parse_attempt"("p_account_id" bigint, "p_attempt_id" bigint, "p_generation" bigint, "p_result" "jsonb", "p_result_schema_version" smallint) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_generation bigint;
  v_status text;
  v_result jsonb;
  v_result_schema_version smallint;
begin
  update public.ai_parse_attempts
     set status = 'completed', result = p_result, result_schema_version = p_result_schema_version
   where id = p_attempt_id
     and account_id = p_account_id
     and status = 'in_progress'
     and generation = p_generation;

  if found then
    return jsonb_build_object('outcome', 'applied');
  end if;

  select generation, status, result, result_schema_version
    into v_generation, v_status, v_result, v_result_schema_version
  from public.ai_parse_attempts
  where id = p_attempt_id and account_id = p_account_id;

  if not found then
    raise exception 'ai_parse_attempts % is not confirmable for account %', p_attempt_id, p_account_id;
  end if;

  if v_generation = p_generation and v_status = 'completed' then
    -- Idempotent retry of THIS SAME generation's own already-applied
    -- confirm (e.g. a lost-response network retry) — success, not merely
    -- "superseded by someone else".
    return jsonb_build_object('outcome', 'applied');
  end if;

  -- Either a newer generation already reclaimed this row (v_generation !=
  -- p_generation), or this generation's own reservation was already
  -- released through a different path (e.g. a client-side timeout) before
  -- this confirm arrived. Either way this call must not touch status,
  -- result, or ai_usage on another generation's behalf.
  if v_status = 'completed' then
    return jsonb_build_object(
      'outcome', 'superseded', 'status', v_status,
      'result', v_result, 'result_schema_version', v_result_schema_version
    );
  end if;

  return jsonb_build_object('outcome', 'superseded', 'status', v_status);
end;
$$;

CREATE OR REPLACE FUNCTION "public"."connection_is_active_for_caller"("p_connection_id" bigint) RETURNS boolean
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  return exists (
    select 1 from public.connections c
    where c.id = p_connection_id
      and c.status = 'accepted'
      and (
        c.household_account_id = public.current_context_id()
        or c.shadchanus_account_id = public.current_context_id()
      )
  );
end;
$$;

CREATE OR REPLACE FUNCTION "public"."consent_to_republish_listing"("p_single_id" bigint) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  delete from public.listing_withdrawal_locks ll
    where ll.account_id = public.current_context_id()
      and ll.single_id = p_single_id
      and exists (
        select 1
        from public.account_members am
          join public.singles s on s.member_id = am.id
        where am.account_id = public.current_context_id()
          and am.user_id = auth.uid()
          and am.role in ('single', 'self_manager')
          and s.id = ll.single_id
      );
end;
$$;

CREATE OR REPLACE FUNCTION "public"."create_child_grant"("p_target_single_id" bigint, "p_grantee_email" "text", "p_access_level" "text" DEFAULT 'read'::"text") RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_proposer_account_id bigint := public.current_context_id();
  v_proposer_kind text;
  v_token text;
  v_single public.singles;
  v_lock_account_id bigint;
  v_lock_accounts bigint[];
  v_member_role text;
begin
  -- Validated early, ahead of the authorization checks below: a malformed
  -- access_level is a caller bug, not an authorization question, and the
  -- CHECK constraint on child_grants would otherwise report it as an opaque
  -- constraint-violation instead of this clear message.
  if p_access_level not in ('read', 'comment', 'edit') then
    raise exception 'access_level must be one of read, comment, edit (got %)', p_access_level
      using errcode = 'check_violation';
  end if;

  -- Caller must be an active member of the current context with owning role
  if v_proposer_account_id is null or not exists (
    select 1 from public.account_members am
    where am.account_id = v_proposer_account_id
      and am.user_id = auth.uid()
      and am.status = 'active'
      and am.role in ('parent_admin', 'self_manager')
  ) then
    raise exception 'create_child_grant requires an active parent_admin or self_manager membership of the current context'
      using errcode = 'insufficient_privilege';
  end if;
  perform public.demo_assert_registered_actor(v_proposer_account_id, auth.uid(), 'child grant creation');

  -- Current context must be a household (grants are household-to-household)
  select kind into v_proposer_kind from public.accounts where id = v_proposer_account_id;
  if v_proposer_kind <> 'household' then
    raise exception 'grants can only be proposed from a household context'
      using errcode = 'check_violation';
  end if;

  -- Target single must exist and belong to the proposer's account
  select * into v_single
  from public.singles
  where id = p_target_single_id
    and account_id = v_proposer_account_id
  for share;

  if not found then
    raise exception 'single % not found in this household', p_target_single_id
      using errcode = 'check_violation';
  end if;

  v_lock_accounts := array[v_proposer_account_id, v_single.account_id];
  for v_lock_account_id in
    select distinct account_id
    from unnest(v_lock_accounts) requested(account_id)
    where account_id is not null
    order by account_id
  loop
    perform public.account_storage_lock(v_lock_account_id);
  end loop;
  perform public.demo_lock_account_axes(v_lock_accounts, 'update');

  -- Re-read the target parent after the ordered endpoint locks.  The child
  -- grant trigger will take KEY SHARE on these same accounts during INSERT.
  select * into v_single
  from public.singles
  where id = p_target_single_id
    and account_id = v_proposer_account_id
  for share;

  if not found then
    raise exception 'single % not found in this household', p_target_single_id
      using errcode = 'check_violation';
  end if;

  -- Generate token and store hash
  v_token := encode(extensions.gen_random_bytes(32), 'hex');

  insert into public.child_grants (
    proposer_account_id, target_single_id, token_hash, expires_at, access_level
  ) values (
    v_proposer_account_id, p_target_single_id,
    encode(extensions.digest(v_token, 'sha256'), 'hex'),
    now() + interval '7 days',
    p_access_level
  );

  perform public.demo_register_seed_resource(
    'child_grant',
    (select id from public.child_grants
     where token_hash = encode(extensions.digest(v_token, 'sha256'), 'hex')),
    v_proposer_account_id
  );

  return v_token;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."create_connection_invite"() RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint := public.current_context_id();
  v_kind text;
  v_token text;
  v_invite_id bigint;
begin
  if v_account_id is null or not exists (
    select 1 from public.account_members am
    where am.account_id = v_account_id and am.user_id = auth.uid() and am.status = 'active'
  ) then
    raise exception 'create_connection_invite requires an active membership of the current context'
      using errcode = 'insufficient_privilege';
  end if;
  perform public.demo_assert_registered_actor(v_account_id, auth.uid(), 'connection invite creation');

  select kind into v_kind from public.accounts where id = v_account_id;
  v_token := encode(extensions.gen_random_bytes(32), 'hex');

  insert into public.connection_invites (
    inviter_account_id, inviter_kind, token_hash, expires_at
  ) values (
    v_account_id, v_kind,
    encode(extensions.digest(v_token, 'sha256'), 'hex'),
    now() + interval '7 days'
  ) returning id into v_invite_id;

  perform public.demo_register_seed_resource(
    'connection_invite', v_invite_id, v_account_id
  );

  return v_token;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."create_invite"("p_email" "text", "p_role" "text", "p_target_single_id" bigint DEFAULT NULL::bigint) RETURNS "public"."invites"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_membership_id bigint;
  v_caller_role text;
  v_account_kind text;
  v_invite public.invites;
begin
  v_account_id := public.current_context_id();
  perform public.demo_assert_registered_actor(v_account_id, auth.uid(), 'membership invite creation');

  if public.demo_seed_service_authorized(v_account_id) then
    -- The first official invite is created by the service-owned seed lease
    -- before the synthetic root actor has accepted membership.  Resolve the
    -- already-existing real owner, never a browser-supplied identity.
    select am.id, am.role into v_membership_id, v_caller_role
    from public.account_members am
    where am.account_id = v_account_id
      and am.status = 'active'
    order by am.id
    limit 1;
  else
    select am.id, am.role into v_membership_id, v_caller_role
    from public.account_members am
    where am.account_id = v_account_id
      and am.user_id = auth.uid()
      and am.status = 'active'
    order by am.id
    limit 1;
  end if;

  if v_membership_id is null then
    raise exception 'no active membership of the current context'
      using errcode = 'insufficient_privilege';
  end if;

  if not public.is_invite_capable_role(v_caller_role) then
    raise exception 'role % may not send invites', v_caller_role
      using errcode = 'insufficient_privilege';
  end if;

  if public.role_authority(p_role) > public.role_authority(v_caller_role) then
    raise exception 'cannot invite role % above your own authority', p_role
      using errcode = 'insufficient_privilege';
  end if;

  select kind into v_account_kind from public.accounts where id = v_account_id;

  if v_account_kind = 'household' and p_role not in ('parent_admin', 'helper', 'single') then
    raise exception 'role % is not invitable into a household-kind account', p_role
      using errcode = 'check_violation';
  end if;

  if v_account_kind = 'shadchanus' and p_role <> 'shadchan' then
    raise exception 'role % is not invitable into a shadchanus-kind account', p_role
      using errcode = 'check_violation';
  end if;

  -- Story 6.1 (AC-2, AC-4): a single-role invite always names a target — the
  -- check constraint would catch a null one too, but this is a clearer
  -- client message than a bare constraint violation.
  if p_role = 'single' and p_target_single_id is null then
    raise exception 'a single-role invite requires a target single'
      using errcode = 'check_violation';
  end if;

  -- Story 6.1 (AC-4): refuses an already-linked target at creation time
  -- (UX only — accept_invite() fails closed independently if the target
  -- becomes linked in the window between invite and acceptance).
  if p_target_single_id is not null and not exists (
    select 1 from public.singles s
    where s.id = p_target_single_id
      and s.account_id = v_account_id
      and s.member_id is null
  ) then
    raise exception 'single % not found in current account', p_target_single_id
      using errcode = 'check_violation';
  end if;

  insert into public.invites (email, account_id, role, invited_by, target_single_id)
  values (p_email, v_account_id, p_role, v_membership_id, p_target_single_id)
  returning * into v_invite;

  perform public.demo_register_seed_resource(
    'invite', v_invite.id, v_account_id
  );

  return v_invite;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."create_reference_for_shidduch"("p_shidduchim_id" bigint, "p_name_en" "text" DEFAULT NULL::"text", "p_name_he" "text" DEFAULT NULL::"text", "p_relationship" "text" DEFAULT NULL::"text", "p_phone" "text" DEFAULT NULL::"text", "p_school" "text" DEFAULT NULL::"text", "p_grad_year" integer DEFAULT NULL::integer, "p_relationship_override" "text" DEFAULT NULL::"text") RETURNS SETOF "public"."references"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_reference_id bigint;
  v_link_id bigint;
begin
  -- RULING 7 / R7: a reference exists only inside a shidduch's context. The
  -- two-call client path (insert, then link_reference_to_shidduch) could mint
  -- an orphan whenever the second call failed. Both inserts happen here, in
  -- one statement, so the orphan state is unreachable by construction rather
  -- than merely discouraged.
  --
  -- SECURITY DEFINER, deliberately, so that direct INSERT on "references" can
  -- be revoked from `authenticated` and this becomes the only door. That
  -- turns the two checks below from belt-and-braces into the ONLY enforcement
  -- there is: under DEFINER the RLS policies on "references" and
  -- reference_links (05_policies.sql:423-431 and :641-650) no longer apply to
  -- this function, and BOTH of their conjuncts have to be re-stated here.
  -- The account scope was already re-implemented; the role check was not, and
  -- omitting it would have let a `single` write to the reference book that
  -- Story 6.3 denies them. Do not remove either check.
  v_account_id := public.current_context_id();
  if v_account_id is null then
    raise exception 'no account context for create_reference_for_shidduch';
  end if;

  if public.current_member_role() = 'single' then
    raise exception 'a single cannot create references'
      using errcode = 'insufficient_privilege';
  end if;

  if not exists (
    select 1 from public.shidduchim s
    where s.id = p_shidduchim_id and s.account_id = v_account_id
  ) then
    raise exception 'shidduch % not found in current account', p_shidduchim_id;
  end if;

  insert into public."references" (
    account_id, name_en, name_he, relationship, phone, school, grad_year
  ) values (
    v_account_id, p_name_en, p_name_he, p_relationship, p_phone, p_school, p_grad_year
  )
  returning id into v_reference_id;

  insert into public.reference_links (
    account_id, reference_id, shidduchim_id, call_status, relationship_override
  ) values (
    v_account_id, v_reference_id, p_shidduchim_id, 'not_started', p_relationship_override
  )
  returning id into v_link_id;

  insert into public.interactions (
    account_id, target_type, target_id, scope, reference_link_id, kind, body, metadata
  ) values (
    v_account_id, 'reference', v_reference_id, 'shidduch', v_link_id, 'link_created',
    null, jsonb_build_object('shidduchim_id', p_shidduchim_id)
  );

  return query select * from public."references" where id = v_reference_id;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."create_shidduch"("p_single_id" bigint, "p_shadchan_id" bigint DEFAULT NULL::bigint, "p_name_en" "text" DEFAULT NULL::"text", "p_name_he" "text" DEFAULT NULL::"text", "p_father_en" "text" DEFAULT NULL::"text", "p_father_he" "text" DEFAULT NULL::"text", "p_mother_en" "text" DEFAULT NULL::"text", "p_mother_he" "text" DEFAULT NULL::"text", "p_dob" "date" DEFAULT NULL::"date", "p_background" "text" DEFAULT NULL::"text", "p_marital_status" "text" DEFAULT NULL::"text", "p_existing_children_note" "text" DEFAULT NULL::"text", "p_seminary_en" "text" DEFAULT NULL::"text", "p_seminary_he" "text" DEFAULT NULL::"text", "p_shul_en" "text" DEFAULT NULL::"text", "p_shul_he" "text" DEFAULT NULL::"text", "p_location_en" "text" DEFAULT NULL::"text", "p_location_he" "text" DEFAULT NULL::"text", "p_age" integer DEFAULT NULL::integer, "p_height" "text" DEFAULT NULL::"text", "p_origin" "text" DEFAULT 'manual'::"text", "p_initial_state" "public"."pipeline_state" DEFAULT 'new'::"public"."pipeline_state", "p_visibility" "text" DEFAULT 'shared'::"text", "p_redt_date" "date" DEFAULT NULL::"date", "p_person_gender" "text" DEFAULT NULL::"text", "p_kohen_status" "text" DEFAULT 'unknown'::"text", "p_suggested_by_name" "text" DEFAULT NULL::"text", "p_suggested_by_phone" "text" DEFAULT NULL::"text") RETURNS SETOF "public"."shidduchim"
    SECURITY DEFINER
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_single_id bigint;
  v_owner_member_id bigint;
  v_id bigint;
  v_redt_date date;
  v_gender text;
  v_shadchan_archived_at timestamp with time zone;
begin
  v_account_id := public.current_context_id();
  if public.current_member_role() = 'single' then
    raise exception 'new row violates row-level security policy for table "shidduchim"'
      using errcode = 'insufficient_privilege';
  end if;
  if v_account_id is null then
    raise exception 'no account context for create_shidduch (no account exists)';
  end if;

  if p_initial_state not in ('new', 'look_into', 'not_sure', 'for_sure_not') then
    raise exception 'invalid initial pipeline_state: % (decision states are reachable only from look_into)', p_initial_state
      using errcode = 'check_violation';
  end if;

  -- Lifecycle writers use one parent-first order: parent rows, account
  -- advisory lock, then the shadchan row and child rows.
  select c.id into v_single_id
  from public.singles c
  where c.id = p_single_id
    and c.account_id = v_account_id
  for share;

  if not found then
    raise exception 'single % not found in current account', p_single_id;
  end if;

  perform public.account_storage_lock(v_account_id);

  if p_shadchan_id is not null then
    select s.archived_at into v_shadchan_archived_at
    from public.shadchanim s
    where s.id = p_shadchan_id
      and s.account_id = v_account_id
    for share;

    if not found or v_shadchan_archived_at is not null then
      raise exception 'shadchan % not found in current account', p_shadchan_id;
    end if;
  end if;

  select am.id into v_owner_member_id
  from public.account_members am
  where am.user_id = auth.uid() and am.account_id = v_account_id
  order by am.id
  limit 1;

  v_redt_date := coalesce(p_redt_date, current_date);

  insert into public.shidduchim (
    account_id, single_id, shadchan_id,
    name_en, name_he,
    father_en, father_he, mother_en, mother_he,
    dob, background, marital_status, existing_children_note,
    seminary_en, seminary_he,
    shul_en, shul_he, location_en, location_he,
    age, height,
    pipeline_state, first_suggested_by, first_suggested_at, redt_date,
    origin, owner_member_id, visibility,
    person_gender, kohen_status, suggested_by_name, suggested_by_phone
  ) values (
    v_account_id, p_single_id, p_shadchan_id,
    p_name_en, p_name_he,
    p_father_en, p_father_he, p_mother_en, p_mother_he,
    p_dob, p_background, p_marital_status, p_existing_children_note,
    p_seminary_en, p_seminary_he,
    p_shul_en, p_shul_he, p_location_en, p_location_he,
    p_age, p_height,
    p_initial_state, p_shadchan_id, v_redt_date, v_redt_date,
    p_origin, v_owner_member_id, p_visibility,
    p_person_gender, p_kohen_status, p_suggested_by_name, p_suggested_by_phone
  )
  returning id into v_id;

  -- The first redt event. The refresh trigger keeps shidduchim.redt_date etc.
  -- in sync as more redts are added.
  insert into public.redts (account_id, shidduchim_id, shadchan_id, redt_date)
  values (v_account_id, v_id, p_shadchan_id, v_redt_date);

  -- Record the headline seminary/yeshiva as the first education entry. The
  -- prospect is the opposite gender of the single (a match for a girl is a
  -- boy -> yeshiva; a match for a boy is a girl -> seminary). Additional
  -- education entries via add_education().
  if p_seminary_en is not null or p_seminary_he is not null then
    select gender into v_gender from public.singles where id = p_single_id;
    insert into public.shidduch_education (account_id, shidduchim_id, kind, name_en, name_he)
    values (
      v_account_id, v_id,
      case when v_gender = 'male' then 'seminary' else 'yeshiva' end,
      p_seminary_en, p_seminary_he
    );
  end if;

  return query select * from public.shidduch_row(v_id);
end;
$$;

CREATE OR REPLACE FUNCTION "public"."create_thread"("p_subject_type" "text", "p_subject_id" bigint DEFAULT NULL::bigint, "p_participant_member_ids" bigint[] DEFAULT '{}'::bigint[], "p_visibility" "text" DEFAULT NULL::"text", "p_connection_id" bigint DEFAULT NULL::bigint) RETURNS "public"."threads"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_connection_id bigint;
  v_household_account_id bigint;
  v_shadchanus_account_id bigint;
  v_member_id bigint;
  v_visibility text;
  v_thread public.threads;
  v_participant_id bigint;
begin
  if p_connection_id is not null then
    -- AC-1: the caller's active context must be one side of THIS
    -- connection, currently accepted — anything else raises 42501. This
    -- also covers "no active context at all" for free: current_context_id()
    -- is then NULL, which never equals either side, so
    -- connection_is_active_for_caller() returns false.
    if not public.connection_is_active_for_caller(p_connection_id) then
      raise exception 'connection % is not active for the current context', p_connection_id
        using errcode = '42501';
    end if;
    v_connection_id := p_connection_id;
    v_account_id := null;
    select c.household_account_id, c.shadchanus_account_id
      into v_household_account_id, v_shadchanus_account_id
      from public.connections c
      where c.id = p_connection_id;
  else
    v_account_id := public.current_context_id();
    if v_account_id is null then
      raise exception 'no account context for create_thread (no account exists)';
    end if;
    v_connection_id := null;
  end if;

  v_member_id := public.current_member_id();
  if v_member_id is null then
    raise exception 'no active membership for create_thread';
  end if;

  if p_subject_type not in ('shidduch', 'relationship') then
    raise exception 'invalid thread subject_type: %', p_subject_type
      using errcode = 'check_violation';
  end if;

  -- Never cross the account boundary (AD-1): the subject shidduch must
  -- belong to the RELEVANT household — the caller's own account on the
  -- account axis; the connection's HOUSEHOLD side on the connection axis
  -- (AC-2/AD-4), never `current_context_id()` — a shadchan's active context
  -- is always their shadchanus account, which by AD-2 may never contain a
  -- household domain row and therefore holds no `shidduchim` at all. Under
  -- an account-only check this would raise for every shadchan caller.
  if p_subject_type = 'shidduch' and not exists (
    select 1 from public.shidduchim
    where id = p_subject_id
      and account_id = coalesce(v_household_account_id, v_account_id)
  ) then
    raise exception 'shidduch % not found in current account', p_subject_id;
  end if;

  if p_visibility is not null and p_visibility not in ('open', 'private') then
    raise exception 'invalid thread visibility: %', p_visibility
      using errcode = 'check_violation';
  end if;

  v_visibility := coalesce(
    p_visibility,
    (
      select a.default_thread_visibility from public.accounts a
      where a.id = coalesce(v_account_id, v_household_account_id)
    )
  );

  insert into public.threads (
    account_id, connection_id, subject_type, subject_id, visibility, created_by_member_id
  ) values (
    v_account_id, v_connection_id,
    p_subject_type,
    case when p_subject_type = 'shidduch' then p_subject_id else null end,
    v_visibility, v_member_id
  )
  returning * into v_thread;

  -- The creator is always a participant, from the moment the thread exists
  -- (AC-2). Both scope columns left NULL on purpose (Task 3): NEVER hand-set
  -- account_id/connection_id here — set_thread_participant_defaults()
  -- (04_triggers.sql-wired) copies both from the parent thread, and doing it
  -- twice, in two places, is how the two get out of step.
  insert into public.thread_participants (thread_id, member_id)
  values (v_thread.id, v_member_id);

  -- One row per DISTINCT supplied id (AC-3, AC-7). Fail fast on any id that
  -- is not legal for this thread's axis — never let a caller believe
  -- someone is in a conversation who silently was not added
  -- (.claude/rules/coding-style.md). ON CONFLICT DO NOTHING
  -- (thread_participants_thread_id_member_id_key) absorbs a duplicate in
  -- the array, or the caller's own id repeated, without a second check.
  --
  -- AC-3: for a connection-scoped thread, an id is legal if it is an ACTIVE
  -- account_members row of EITHER side of the connection — cross-side
  -- participants are the whole point of this story. For the account axis,
  -- 7.1's rule is unchanged: the caller's own account only.
  foreach v_participant_id in array coalesce(p_participant_member_ids, '{}') loop
    if v_connection_id is not null then
      if not exists (
        select 1 from public.account_members
        where id = v_participant_id
          and status = 'active'
          and account_id in (v_household_account_id, v_shadchanus_account_id)
      ) then
        raise exception 'member % not found in either side of this connection', v_participant_id;
      end if;
    else
      if not exists (
        select 1 from public.account_members
        where id = v_participant_id and account_id = v_account_id and status = 'active'
      ) then
        raise exception 'member % not found in current account', v_participant_id;
      end if;
    end if;
    insert into public.thread_participants (thread_id, member_id)
    values (v_thread.id, v_participant_id)
    on conflict (thread_id, member_id) do nothing;
  end loop;

  return v_thread;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."cross_account_leak_reports"() RETURNS bigint
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_count bigint;
begin
  select count(*) into v_count
  from public.analytics_events
  where account_id != public.current_context_id();
  return v_count;
end;
$$;

-- The official seed runs as the service role, but it still needs the same
-- account-default and trigger semantics as an authenticated owner.  The
-- request headers below are only accepted together with the service role and
-- an unexpired seed lease; a customer JWT can never opt into this path.
CREATE OR REPLACE FUNCTION "public"."demo_seed_service_authorized"("p_account_id" bigint DEFAULT NULL::bigint) RETURNS boolean
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_headers jsonb;
  v_run_id bigint;
  v_lease_token text;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    return false;
  end if;

  v_headers := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
  v_run_id := nullif(coalesce(v_headers->>'x-demo-run-id', v_headers->>'X-Demo-Run-Id'), '')::bigint;
  v_lease_token := nullif(coalesce(v_headers->>'x-demo-lease-token', v_headers->>'X-Demo-Lease-Token'), '');
  if v_run_id is null or v_lease_token is null then
    return false;
  end if;

  return exists (
    select 1
    from public.demo_runs dr
    where dr.id = v_run_id
      and dr.lease_token = v_lease_token
      and dr.operation = 'seed'
      and dr.status = 'seeding'
      and dr.lease_expires_at > now()
      and (
        p_account_id is null
        or dr.root_account_id = p_account_id
        or exists (
          select 1 from public.demo_run_accounts dra
          where dra.run_id = dr.id and dra.account_id = p_account_id
        )
      )
  );
exception when others then
  -- Header parsing must fail closed, never turn a malformed service request
  -- into a seed authorization.
  return false;
end;
$$;

-- Actor-authenticated listing inserts intentionally use return=minimal while
-- a run is still seeding: active-only preview RLS correctly hides those rows
-- from every browser SELECT. Resolve the inserted row through the marked
-- service client instead, but keep that lookup fenced to the exact live seed
-- lease so it cannot become a generic service-role listing enumerator.
CREATE OR REPLACE FUNCTION public.resolve_demo_listing_id(p_run_id bigint, p_lease_token text, p_account_id bigint, p_listing_type text, p_single_id bigint, p_published_by_member_id bigint)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_headers jsonb;
  v_run public.demo_runs%rowtype;
  v_listing_count integer;
  v_listing_id bigint;
begin
  begin
    v_headers := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::jsonb;
  exception when others then
    raise exception 'demo listing resolution requires valid seed request headers'
      using errcode = 'insufficient_privilege';
  end;
  if coalesce(auth.role(), '') <> 'service_role'
     or p_run_id is null or p_run_id <= 0
     or p_lease_token is null or p_lease_token = ''
     or p_account_id is null or p_account_id <= 0
     or p_published_by_member_id is null or p_published_by_member_id <= 0
     or p_listing_type not in ('shadchan', 'single')
     or (p_listing_type = 'single' and (p_single_id is null or p_single_id <= 0))
     or (p_listing_type = 'shadchan' and p_single_id is not null)
     or coalesce(v_headers->>'x-demo-run-id', '') <> p_run_id::text
     or coalesce(v_headers->>'x-demo-lease-token', '') <> p_lease_token then
    raise exception 'demo listing resolution requires the exact seed service lease'
      using errcode = 'insufficient_privilege';
  end if;

  -- Hold the exact run lock through the final manifest insert.
  select dr.* into strict v_run from public.demo_runs dr
  where dr.id = p_run_id for update;
  if v_run.lease_token is distinct from p_lease_token
     or v_run.operation is distinct from 'seed'
     or v_run.status is distinct from 'seeding'
     or v_run.lease_expires_at is null
     or v_run.lease_expires_at <= clock_timestamp()
     or not exists (select 1 from public.demo_run_accounts dra where dra.run_id = p_run_id and dra.account_id = p_account_id) then
    raise exception 'demo seed lease or account ownership was not found' using errcode = 'insufficient_privilege';
  end if;
  if not exists (
    select 1
    from public.account_members am
    join public.demo_run_users dru on dru.run_id = p_run_id and dru.user_id = am.user_id
    join public.demo_run_actor_intents dai on dai.run_id = dru.run_id and dai.actor_key = dru.actor_key and dai.auth_user_id = dru.user_id and dai.state = 'reconciled'
    where am.id = p_published_by_member_id and am.account_id = p_account_id and am.status = 'active'
      and ((p_listing_type = 'shadchan' and am.role = 'shadchan') or (p_listing_type = 'single' and am.role in ('parent_admin', 'self_manager')))
  ) then
    raise exception 'demo listing publisher is not registered in this run' using errcode = 'insufficient_privilege';
  end if;
  if not exists (
    select 1 from public.accounts a
    where a.id = p_account_id
      and ((p_listing_type = 'shadchan' and a.kind = 'shadchanus') or (p_listing_type = 'single' and a.kind = 'household'))
  ) or (p_listing_type = 'single' and not exists (select 1 from public.singles s where s.id = p_single_id and s.account_id = p_account_id)) then
    raise exception 'demo listing context does not match the registered account' using errcode = 'check_violation';
  end if;

  -- Recheck the lease, exact headers, account manifest and publisher at the
  -- point immediately before resolution/registration.
  select dr.* into strict v_run from public.demo_runs dr
  where dr.id = p_run_id and dr.lease_token = p_lease_token and dr.operation = 'seed'
    and dr.status = 'seeding' and dr.lease_expires_at > clock_timestamp() for update;
  if coalesce(v_headers->>'x-demo-run-id', '') <> p_run_id::text
     or coalesce(v_headers->>'x-demo-lease-token', '') <> p_lease_token
     or not exists (select 1 from public.demo_run_accounts dra where dra.run_id = p_run_id and dra.account_id = p_account_id) then
    raise exception 'demo seed lease or account ownership was not found' using errcode = 'insufficient_privilege';
  end if;
  select count(*), min(l.id) into v_listing_count, v_listing_id
  from public.listings l
  where l.account_id = p_account_id and l.listing_type = p_listing_type
    and l.single_id is not distinct from p_single_id
    and l.published_by_member_id = p_published_by_member_id;
  if v_listing_count = 0 then
    raise exception 'demo listing was not found for the exact seed context' using errcode = 'check_violation';
  elsif v_listing_count > 1 then
    raise exception 'demo listing resolution was ambiguous' using errcode = 'cardinality_violation';
  end if;
  perform public.assert_demo_resource_ownership(p_run_id, 'listing', v_listing_id, true);
  insert into public.demo_run_resources (run_id, resource_type, resource_id)
  values (p_run_id, 'listing', v_listing_id)
  on conflict (run_id, resource_type, resource_id) do nothing;
  return v_listing_id;
exception when no_data_found then
  raise exception 'demo seed lease or account ownership was not found' using errcode = 'insufficient_privilege';
end;
$function$;

CREATE OR REPLACE FUNCTION "public"."current_context_id"() RETURNS bigint
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
begin
  select ms.active_account_id into v_account_id
  from public.member_state ms
  where ms.user_id = auth.uid()
    and exists (
      select 1
      from public.account_members am
      where am.user_id = ms.user_id
        and am.account_id = ms.active_account_id
      and am.status = 'active'
    );

  if v_account_id is null and public.demo_seed_service_authorized() then
    select dr.root_account_id into v_account_id
    from public.demo_runs dr
    where dr.id = nullif(coalesce(
      (current_setting('request.headers', true)::jsonb)->>'x-demo-run-id',
      (current_setting('request.headers', true)::jsonb)->>'X-Demo-Run-Id'
    ), '')::bigint
      and dr.status = 'seeding'
      and dr.operation = 'seed';
  end if;

  return v_account_id;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."delete_inbox_item"("p_item_id" bigint) RETURNS integer
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $function$
declare
  v_account_id bigint;
  v_role text;
  v_item public.inbox_items;
  v_paths text[];
begin
  v_account_id := public.current_context_id();
  v_role := public.current_member_role();

  if v_account_id is null or v_role is null or v_role = 'single' then
    raise exception 'Inbox item deletion is not available to this role'
      using errcode = 'insufficient_privilege';
  end if;

  -- This row lock is the deletion fence. Resolve/attach writers that use the
  -- same row must either commit first (making this refuse) or wait until this
  -- transaction deletes the row and commits.
  select * into v_item
  from public.inbox_items i
  where i.id = p_item_id
    and i.account_id = v_account_id
  for update;

  if not found then
    -- A second call, or a row in another account, is an idempotent no-op.
    -- Do not reveal whether an inaccessible id exists.
    return 0;
  end if;

  if v_item.status not in ('unresolved', 'held', 'dismissed')
     or v_item.resolution_attempt_id is not null then
    raise exception 'Inbox item is no longer deletable';
  end if;

  if v_item.attachments is not null
     and jsonb_typeof(v_item.attachments) <> 'array' then
    raise exception 'This item cannot be deleted automatically.';
  end if;

  -- Storage ownership grammars (also mirrored by the client/FakeRest guard):
  -- G1 browser uploads are account/inbox/item/UUID-v4 plus an optional
  -- one-to-ten-character ASCII alphanumeric extension; G2 email ingest is
  -- account/UUID-v4 with the same extension rule. Both account prefixes must
  -- equal this row's account. Retired or unknown shapes fail closed.
  if exists (
    select 1
    from jsonb_array_elements(coalesce(v_item.attachments, '[]'::jsonb)) as attachment(value)
    where jsonb_typeof(attachment.value) <> 'object'
       or attachment.value ->> 'path' is null
       or (
         attachment.value ->> 'path' !~ (
           '^' || v_account_id::text || '/inbox/' || p_item_id::text
           || '/[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}'
           || '(\.[A-Za-z0-9]{1,10})?$'
         )
         and attachment.value ->> 'path' !~ (
           '^' || v_account_id::text
           || '/[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}'
           || '(\.[A-Za-z0-9]{1,10})?$'
         )
       )
       or attachment.value ->> 'path' ~* '%(2e|2f|5c|25)'
       or attachment.value ->> 'path' ~ '[[:cntrl:]]'
       or position(chr(92) in (attachment.value ->> 'path')) > 0
       or attachment.value ->> 'path' ~ '(^|/)(\.|\.\.)(/|$)'
  ) then
    raise exception 'This item cannot be deleted automatically.';
  end if;

  select coalesce(array_agg(valid_path.path order by valid_path.path), '{}'::text[])
    into v_paths
  from (
    select distinct attachment.value ->> 'path' as path
    from jsonb_array_elements(
      case
        when jsonb_typeof(v_item.attachments) = 'array' then v_item.attachments
        else '[]'::jsonb
      end
    ) as attachment(value)
    where jsonb_typeof(attachment.value) = 'object'
      and not exists (
        select 1
        from public.inbox_items other_item
        cross join lateral jsonb_array_elements(
          case
            when jsonb_typeof(other_item.attachments) = 'array'
              then other_item.attachments
            else '[]'::jsonb
          end
        ) as other_attachment(value)
        where other_item.account_id = v_account_id
          and other_item.id <> p_item_id
          and jsonb_typeof(other_attachment.value) = 'object'
          and other_attachment.value ->> 'path' = attachment.value ->> 'path'
      )
  ) as valid_path;

  delete from public.inbox_items i
  where i.id = p_item_id and i.account_id = v_account_id;
  if not found then
    raise exception 'Inbox item could not be deleted';
  end if;

  insert into public.inbox_attachment_purge (account_id, storage_path)
  select v_account_id, path
  from unnest(v_paths) as queued(path)
  on conflict (account_id, storage_path) do nothing;

  return coalesce(array_length(v_paths, 1), 0);
end;
$function$;

CREATE OR REPLACE FUNCTION "public"."claim_inbox_attachment_purge"() RETURNS TABLE("id" bigint, "storage_path" text)
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $function$
declare
  v_account_id bigint;
  v_role text;
begin
  v_account_id := public.current_context_id();
  v_role := public.current_member_role();

  if v_account_id is null or v_role is null or v_role = 'single' then
    raise exception 'Inbox attachment purge is not available to this role'
      using errcode = 'insufficient_privilege';
  end if;

  -- A path that has become referenced by another Inbox row is removed from
  -- the queue without touching Storage. The exact JSONB scan is intentionally
  -- unbounded: this is the purge recheck, not a paginated UI read. G1 browser
  -- paths carry their Inbox item id and G2 ingest paths are random UUIDs, so
  -- supported writers cannot create a cross-row shared path. A concurrent
  -- insert after this recheck remains a follow-up trigger/interleaving concern;
  -- this PR deliberately avoids adding a writer lock or trigger.
  delete from public.inbox_attachment_purge q
  where q.account_id = v_account_id
    and exists (
      select 1
      from public.inbox_items i
      cross join lateral jsonb_array_elements(
        case
          when jsonb_typeof(i.attachments) = 'array' then i.attachments
          else '[]'::jsonb
        end
      ) as attachment(value)
      where i.account_id = v_account_id
        and jsonb_typeof(attachment.value) = 'object'
        and attachment.value ->> 'path' = q.storage_path
    );

  return query
  select q.id, q.storage_path
  from public.inbox_attachment_purge q
  where q.account_id = v_account_id
  order by q.id;
end;
$function$;

CREATE OR REPLACE FUNCTION "public"."ack_inbox_attachment_purge"("p_paths" text[]) RETURNS integer
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $function$
declare
  v_account_id bigint;
  v_role text;
  v_deleted integer;
begin
  v_account_id := public.current_context_id();
  v_role := public.current_member_role();

  if v_account_id is null or v_role is null or v_role = 'single' then
    raise exception 'Inbox attachment purge is not available to this role'
      using errcode = 'insufficient_privilege';
  end if;

  delete from public.inbox_attachment_purge q
  where q.account_id = v_account_id
    and q.storage_path = any(coalesce(p_paths, '{}'::text[]));

  get diagnostics v_deleted = row_count;
  return v_deleted;
end;
$function$;

CREATE OR REPLACE FUNCTION public.demo_storage_write_fence(p_account_id bigint)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_account_id bigint;
begin
  select id into v_account_id
  from public.accounts
  where id = p_account_id
  for key share;
  if v_account_id is null then
    return false;
  end if;
  return public.demo_seed_service_authorized(p_account_id)
    or not exists (
      select 1 from public.demo_run_accounts dra
      join public.demo_runs dr on dr.id = dra.run_id
      where dra.account_id = p_account_id
        and dr.status in ('seeding', 'active', 'clearing', 'failed')
    )
    or exists (
      select 1 from public.demo_run_accounts dra
      join public.demo_runs dr on dr.id = dra.run_id
      where dra.account_id = p_account_id and dr.status = 'active'
    );
end;
$function$
;

CREATE OR REPLACE FUNCTION "public"."demo_storage_write_allowed"("p_account_id" bigint) RETURNS boolean
    LANGUAGE "sql" VOLATILE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select public.demo_storage_write_fence(p_account_id);
$$;

-- These containment helpers are intentionally declared immediately after
-- current_context_id(): later functions in this pg_dump-ordered file (the
-- notification enqueue/trigger functions and my_contexts()) call them, and
-- PostgreSQL resolves SQL-language function bodies when they are created.
CREATE OR REPLACE FUNCTION "public"."demo_run_for_account"("p_account_id" bigint DEFAULT NULL::bigint) RETURNS bigint
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select dra.run_id
  from public.demo_run_accounts dra
  join public.demo_runs dr on dr.id = dra.run_id
  where dra.account_id = coalesce(p_account_id, public.current_context_id())
    and dr.status in ('seeding', 'active', 'clearing', 'failed')
  order by dr.id desc
  limit 1;
$$;

CREATE OR REPLACE FUNCTION "public"."demo_root_account_for"("p_account_id" bigint) RETURNS bigint
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select dr.root_account_id
  from public.demo_run_accounts dra
  join public.demo_runs dr on dr.id = dra.run_id
  where dra.account_id = p_account_id
    -- A failed run is still a live cleanup handle. Keep mapping a caller's
    -- companion context to its root until clear_demo removes the manifest.
    and dr.status in ('seeding', 'active', 'clearing', 'failed')
  order by dr.id desc
  limit 1;
$$;

CREATE OR REPLACE FUNCTION "public"."demo_bundle_contains_account"("p_run_id" bigint, "p_account_id" bigint) RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select exists (
    select 1
    from public.demo_run_accounts dra
    join public.demo_runs dr on dr.id = dra.run_id
    where dra.run_id = p_run_id
      and dra.account_id = p_account_id
      and dr.status in ('seeding', 'active', 'clearing', 'failed')
  );
$$;

CREATE OR REPLACE FUNCTION "public"."demo_account_is_previewable"("p_account_id" bigint) RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  -- Preview is intentionally narrower than the broader manifest helpers:
  -- seeding/clearing/failed runs remain mapped for compensating cleanup and
  -- simulated dispatch, but browser listing preview is active-only. Requiring
  -- both the caller's active context and the requested target account to be
  -- members of the same active run closes cross-bundle and stale-run access.
  select exists (
    select 1
    from public.demo_run_accounts caller_scope
    join public.demo_runs dr on dr.id = caller_scope.run_id
    join public.demo_run_accounts target_scope
      on target_scope.run_id = dr.id
     and target_scope.account_id = p_account_id
    where caller_scope.account_id = public.current_context_id()
      and dr.status = 'active'
  );
$$;

CREATE OR REPLACE FUNCTION "public"."demo_account_in_active_run"("p_account_id" bigint) RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select exists (
    select 1
    from public.demo_run_accounts dra
    join public.demo_runs dr on dr.id = dra.run_id
    where dra.account_id = p_account_id
      and dr.status in ('seeding', 'active', 'clearing', 'failed')
  );
$$;

CREATE OR REPLACE FUNCTION "public"."demo_scope_is_simulated"("p_account_id" bigint DEFAULT NULL::bigint, "p_connection_id" bigint DEFAULT NULL::bigint) RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  -- Any unfinished demo endpoint is a provider boundary. A mixed
  -- production/demo connection is therefore settled locally as simulated;
  -- the runtime receipt trigger rejects it before a row can be dispatched.
  select case
    when p_account_id is null and p_connection_id is null then false
    else exists (
      select 1
      from public.demo_runs dr
      where dr.status in ('seeding', 'active', 'clearing', 'failed')
        and (
          (p_account_id is not null and exists (
            select 1 from public.demo_run_accounts dra
            where dra.run_id = dr.id and dra.account_id = p_account_id
          ))
          or (p_connection_id is not null and exists (
            select 1 from public.connections c
            where c.id = p_connection_id
              and (c.household_account_id in (
                select dra.account_id from public.demo_run_accounts dra where dra.run_id = dr.id
              ) or c.shadchanus_account_id in (
                select dra.account_id from public.demo_run_accounts dra where dra.run_id = dr.id
              ))
          ))
        )
    )
  end;
$$;

-- Sanitized delivery history for the Settings/reminders surfaces. It never
-- returns an address, message body, token, IP, or storage path. The caller's
-- context must resolve to one ACTIVE run; failed/seeding/clearing runs remain
-- cleanup handles but are not browser history. Every non-null message axis,
-- including both endpoints of a connection axis, must resolve to that exact
-- same run.
CREATE OR REPLACE FUNCTION "public"."demo_delivery_history"() RETURNS TABLE("event_type" text, "status" text, "simulated" boolean, "occurred_at" timestamp with time zone, "resource" text)
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  with current_run as (
    select dr.id as run_id
    from public.demo_run_accounts caller_scope
    join public.demo_runs dr on dr.id = caller_scope.run_id
    where caller_scope.account_id = public.current_context_id()
      and dr.status = 'active'
    order by dr.id desc
    limit 1
  )
  select 'message'::text, mn.status, mn.simulated,
    coalesce(mn.sent_at, mn.created_at) as occurred_at, 'message'::text
  from public.message_notifications mn
  cross join current_run cr
  left join public.connections c on c.id = mn.connection_id
  where cr.run_id is not null
    and mn.simulated is true
    and (mn.account_id is not null or mn.connection_id is not null)
    and (
      mn.account_id is null
      or exists (
        select 1
        from public.demo_run_accounts dra
        where dra.run_id = cr.run_id and dra.account_id = mn.account_id
      )
    )
    and (
      mn.connection_id is null
      or (
        c.id is not null
        and exists (
          select 1
          from public.demo_run_accounts dra
          where dra.run_id = cr.run_id and dra.account_id = c.household_account_id
        )
        and exists (
          select 1
          from public.demo_run_accounts dra
          where dra.run_id = cr.run_id and dra.account_id = c.shadchanus_account_id
        )
      )
    )
  union all
  select 'reminder'::text, tn.status, tn.simulated,
    coalesce(tn.sent_at, tn.created_at), 'task'::text
  from public.task_notifications tn
  cross join current_run cr
  where cr.run_id is not null
    and tn.simulated is true
    and exists (
      select 1 from public.demo_run_accounts dra
      where dra.run_id = cr.run_id and dra.account_id = tn.account_id
    )
  union all
  select 'share'::text, 'accessed'::text, sal.simulated, sal.accessed_at, sal.resource
  from public.share_access_log sal
  join public.share_links sl on sl.id = sal.share_link_id
  cross join current_run cr
  where cr.run_id is not null
    and sal.simulated is true
    and exists (
      select 1 from public.demo_run_accounts dra
      where dra.run_id = cr.run_id and dra.account_id = sl.account_id
    )
  order by occurred_at desc;
$$;

-- The root is the only account carrying accounts.demo=true. Companion
-- contexts still need the existing demo banner and status surfaces.
CREATE OR REPLACE FUNCTION "public"."current_account_demo"() RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select coalesce(
    (select a.demo from public.accounts a where a.id = public.current_context_id()),
    false
  ) or public.demo_account_in_active_run(public.current_context_id());
$$;

-- Identity/clearability stays visible for a caller stranded in a retained
-- seeding/clearing/failed run, while the listing preview itself remains
-- active-only through demo_account_is_previewable(). This is a sanitized,
-- caller-scoped boolean; it never accepts an account id from the browser.
CREATE OR REPLACE FUNCTION "public"."current_account_demo_previewable"() RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select public.demo_account_is_previewable(public.current_context_id());
$$;

-- Sanitized listing projection for the active demo bundle visible to the
-- caller's current context. This deliberately returns only account ids: no
-- run, root, context, user, lease, or credential columns cross the browser
-- boundary. Ordinary callers receive an empty projection.
CREATE OR REPLACE FUNCTION "public"."current_demo_preview_accounts"()
RETURNS TABLE("account_id" bigint)
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  with caller_run as (
    select dra.run_id
    from public.demo_run_accounts dra
    join public.demo_runs dr on dr.id = dra.run_id
    where dra.account_id = public.current_context_id()
      and dr.status = 'active'
    order by dra.run_id desc
    limit 1
  )
  select distinct dra.account_id
  from public.demo_run_accounts dra
  join caller_run cr on cr.run_id = dra.run_id
  join public.demo_runs dr on dr.id = dra.run_id
  where dr.status = 'active';
$$;

CREATE OR REPLACE FUNCTION "public"."current_member_id"() RETURNS bigint
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_member_id bigint;
begin
  select am.id into v_member_id
  from public.account_members am
  where am.user_id = auth.uid()
    and am.account_id = public.current_context_id()
    and am.status = 'active'
  order by am.id
  limit 1;

  if v_member_id is null and public.demo_seed_service_authorized() then
    select am.id into v_member_id
    from public.account_members am
    where am.account_id = public.current_context_id()
      and am.status = 'active'
    order by am.id
    limit 1;
  end if;

  return v_member_id;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."current_member_role"() RETURNS "text"
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select am.role
  from public.account_members am
  where am.id = public.current_member_id();
$$;

CREATE OR REPLACE FUNCTION "public"."delete_push_subscription_by_endpoint"("p_endpoint" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  delete from public.push_subscriptions where endpoint = p_endpoint;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."duplicate_flag_false_positive_rate"() RETURNS numeric
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_total bigint;
  v_dismissed bigint;
begin
  select count(*) into v_total
  from public.analytics_events
  where account_id = public.current_context_id()
    and event_type = 'duplicate_confirmed';

  if v_total = 0 then
    return 0;
  end if;

  select count(*) into v_dismissed
  from public.analytics_events
  where account_id = public.current_context_id()
    and event_type = 'duplicate_confirmed'
    and (properties->>'dismissed')::boolean = true;

  return round((v_dismissed::numeric / v_total::numeric) * 100, 2);
end;
$$;

CREATE OR REPLACE FUNCTION "public"."end_connection"("p_connection_id" bigint) RETURNS "public"."connections"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_connection public.connections;
  v_actor_account_id bigint := public.current_context_id();
begin
  select * into v_connection from public.connections where id = p_connection_id;

  if not found
     or v_actor_account_id is null
     or v_actor_account_id not in (v_connection.household_account_id, v_connection.shadchanus_account_id)
     or not exists (
    select 1 from public.account_members am
    where am.account_id = v_actor_account_id and am.user_id = auth.uid() and am.status = 'active'
  ) then
    raise exception 'connection % not found', p_connection_id;
  end if;

  if v_connection.status = 'ended' then
    raise exception 'connection % has already ended', p_connection_id
      using errcode = 'check_violation';
  end if;

  update public.connections
  set status = 'ended', ended_at = now(), ended_by_account_id = v_actor_account_id
  where id = p_connection_id
  returning * into v_connection;

  return v_connection;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."enforce_connection_kinds"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  v_household_kind text;
  v_shadchanus_kind text;
begin
  select kind into v_household_kind from public.accounts where id = new.household_account_id;
  select kind into v_shadchanus_kind from public.accounts where id = new.shadchanus_account_id;

  if v_household_kind is distinct from 'household' then
    raise exception 'connections.household_account_id % is not a household-kind account', new.household_account_id
      using errcode = 'check_violation';
  end if;

  if v_shadchanus_kind is distinct from 'shadchanus' then
    raise exception 'connections.shadchanus_account_id % is not a shadchanus-kind account', new.shadchanus_account_id
      using errcode = 'check_violation';
  end if;

  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."enforce_household_scope"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  if not exists (
    select 1 from public.accounts
    where id = new.account_id
      and (
        kind = 'household'
        or (
          kind = 'shadchanus'
          and tg_table_name in (
            'singles',
            'shadchanim',
            'shidduchim',
            'resumes',
            'resume_photos',
            'references',
            'reference_links',
            'date_records',
            'redts',
            'shidduch_education',
            'shidduchim_external_links',
            'identity_signals'
          )
        )
      )
  ) then
    -- Preserve the established denial vocabulary for cross-account probes
    -- while still allowing the explicit standalone-shadchanus allowlist.
    raise exception 'account % is not a household-kind account or cannot own % domain rows', new.account_id, tg_table_name
      using errcode = 'check_violation';
  end if;

  return new;
end;
$$;

-- Clear-conflict predicate for the straight-shidduch boundary. This is
-- deliberately narrow: only exact, explicit values block a write. NULL,
-- unknown, and non-standard values remain allowed and are not treated as a
-- certification either way.
CREATE OR REPLACE FUNCTION "public"."has_known_halachic_conflict"(
  "p_target_gender" text,
  "p_target_kohen_status" text,
  "p_target_marital_status" text,
  "p_person_gender" text,
  "p_person_kohen_status" text,
  "p_person_marital_status" text
) RETURNS boolean
    LANGUAGE "sql" IMMUTABLE
    SET "search_path" TO ''
    AS $$
  with facts as (
    select
      lower(trim(coalesce(p_target_gender, ''))) as target_gender,
      lower(trim(coalesce(p_target_kohen_status, ''))) as target_kohen,
      lower(trim(coalesce(p_target_marital_status, ''))) as target_marital,
      lower(trim(coalesce(p_person_gender, ''))) as person_gender,
      lower(trim(coalesce(p_person_kohen_status, ''))) as person_kohen,
      lower(trim(coalesce(p_person_marital_status, ''))) as person_marital
  )
  select
    (
      target_gender in ('male', 'female')
      and person_gender in ('male', 'female')
      and target_gender = person_gender
    )
    or (
      target_kohen in ('yes', 'true', 'kohen')
      and person_marital in ('divorced', 'divorcee', 'gerushah', 'gerushin')
    )
    or (
      person_kohen in ('yes', 'true', 'kohen')
      and target_marital in ('divorced', 'divorcee', 'gerushah', 'gerushin')
    )
  from facts;
$$;

CREATE OR REPLACE FUNCTION "public"."shidduch_has_known_halachic_conflict"(
  "p_single_id" bigint,
  "p_person_gender" text,
  "p_person_kohen_status" text,
  "p_person_marital_status" text
) RETURNS boolean
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select coalesce(public.has_known_halachic_conflict(
    s.gender,
    s.kohen_status,
    s.marital_status,
    p_person_gender,
    p_person_kohen_status,
    p_person_marital_status
  ), false)
  from public.singles s
  where s.id = p_single_id;
$$;

CREATE OR REPLACE FUNCTION "public"."validate_shidduch_halachic_eligibility"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  -- Serialize candidate writes with edits to the target single's recorded
  -- facts. The lock is transaction-scoped; the following SELECT therefore
  -- observes the committed facts after a concurrent writer releases it.
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('myshadchan.halachic.single:' || new.single_id::text, 0)
  );

  if coalesce(public.shidduch_has_known_halachic_conflict(
    new.single_id,
    new.person_gender,
    new.kohen_status,
    new.marital_status
  ), false) then
    raise exception 'This suggestion conflicts with a recorded detail.'
      using errcode = 'check_violation';
  end if;

  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."validate_single_halachic_eligibility"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended('myshadchan.halachic.single:' || new.id::text, 0)
  );

  if exists (
    select 1
    from public.shidduchim s
    where s.single_id = new.id
      and public.has_known_halachic_conflict(
        new.gender,
        new.kohen_status,
        new.marital_status,
        s.person_gender,
        s.kohen_status,
        s.marital_status
      )
  ) then
    raise exception 'This change conflicts with a recorded detail.'
      using errcode = 'check_violation';
  end if;

  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."enforce_membership_role_matches_context"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  v_kind text;
begin
  select kind into v_kind from public.accounts where id = new.account_id;

  if new.role = 'shadchan' and v_kind is distinct from 'shadchanus' then
    raise exception 'a shadchan-role membership requires a shadchanus-kind account'
      using errcode = 'check_violation';
  end if;

  if new.role <> 'shadchan' and v_kind is distinct from 'household' then
    raise exception 'role % requires a household-kind account', new.role
      using errcode = 'check_violation';
  end if;

  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."enforce_pipeline_transition"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if new.pipeline_state is distinct from old.pipeline_state then
    if not exists (
      select 1 from public.pipeline_transitions t
      where t.from_state = old.pipeline_state
        and t.to_state = new.pipeline_state
    ) and not exists (
      select 1
      from public.shidduch_stage_undo_context c
      where c.transaction_id = txid_current()
        and c.shidduch_id = old.id
        and c.from_state = old.pipeline_state
        and c.to_state = new.pipeline_state
    ) then
      raise exception 'illegal pipeline transition: % -> %', old.pipeline_state, new.pipeline_state
        using errcode = 'check_violation';
    end if;
  end if;
  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."record_shidduch_stage_transition"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_context public.shidduch_stage_undo_context;
  v_account_id bigint;
  v_member_id bigint;
begin
  if new.pipeline_state is not distinct from old.pipeline_state then
    return new;
  end if;

  select c.* into v_context
  from public.shidduch_stage_undo_context c
  where c.transaction_id = txid_current()
    and c.shidduch_id = old.id;

  v_account_id := public.current_context_id();
  v_member_id := public.current_member_id();

  insert into public.shidduch_stage_transitions (
    shidduch_id,
    account_id,
    actor_member_id,
    from_state,
    to_state,
    previous_close_reason,
    produced_close_reason,
    undo_of_id
  ) values (
    new.id,
    new.account_id,
    v_member_id,
    old.pipeline_state,
    new.pipeline_state,
    old.close_reason,
    new.close_reason,
    case when v_context.transition_id is not null then v_context.transition_id else null end
  );

  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."enforce_share_link_revoke_once"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  if old.revoked_at is not null
     and new.revoked_at is distinct from old.revoked_at then
    raise exception 'a revoked share link cannot be un-revoked';
  end if;
  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."enforce_shidduch_initial_state"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  if new.pipeline_state not in ('new', 'look_into', 'not_sure', 'for_sure_not') then
    raise exception 'a shidduch cannot be created in decision state % (reachable only from look_into)', new.pipeline_state
      using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."enqueue_due_task_notifications"("p_now" timestamp with time zone DEFAULT "now"()) RETURNS integer
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_count integer;
  v_account_id bigint;
  v_shadchan_id bigint;
begin
  -- Lifecycle lock order is account advisory fence -> shadchan row lock.
  -- Lock every due account before rebuilding candidates so archive cannot
  -- commit a target transition in the middle of this enqueue operation.
  for v_account_id in
    select distinct t.account_id
    from public.tasks t
    where t.done_date is null
      and t.due_date is not null
      and t.due_date <= p_now
      and 'email' = any (t.delivery_channels)
    order by t.account_id
  loop
    perform public.account_storage_lock(v_account_id);
    for v_shadchan_id in
      select distinct t.target_id
      from public.tasks t
      where t.account_id = v_account_id
        and t.done_date is null
        and t.due_date is not null
        and t.due_date <= p_now
        and 'email' = any (t.delivery_channels)
        and t.target_type = 'shadchan'
        and t.target_id is not null
      order by t.target_id
    loop
      perform 1
      from public.shadchanim sh
      where sh.id = v_shadchan_id
        and sh.account_id = v_account_id
      for share;
    end loop;
  end loop;

  with candidates as (
    select
      t.id as task_id,
      t.account_id,
      t.due_date,
      m.email::text as recipient_email,
      public.demo_scope_is_simulated(t.account_id, null) as simulated,
      case
        when t.member_id is null then 'skipped'
        when m.email is null then 'failed'
        else 'pending'
      end as status,
      case
        when t.member_id is null then 'unassigned — no member_id set (deliberate, not a delivery failure)'
        when m.email is null then 'member_id names no live or no enabled member of this task''s own account'
        else null
      end as error
    from public.tasks t
    left join public.members m
      on m.id = t.member_id and public.is_deliverable_member(m.id, t.account_id)
    where t.done_date is null
      and t.due_date is not null
      and t.due_date <= p_now
      and 'email' = any (t.delivery_channels)
      and (
        t.target_type <> 'shadchan'
        or exists (
          select 1
          from public.shadchanim sh
          where sh.id = t.target_id
            and sh.account_id = t.account_id
            and sh.archived_at is null
        )
      )
  ),
  inserted as (
    insert into public.task_notifications (account_id, task_id, channel, due_date, status, recipient_email, error, simulated, sent_at)
    select candidates.account_id, candidates.task_id, 'email', candidates.due_date,
      case when candidates.simulated then 'sent' else candidates.status end,
      candidates.recipient_email,
      case when candidates.simulated then 'simulated demo delivery' else candidates.error end,
      candidates.simulated,
      case when candidates.simulated then now() else null end
    from candidates
    on conflict (task_id, channel, due_date) do nothing
    returning 1
  )
  select count(*) into v_count from inserted;

  return v_count;
end;
$$;

-- Export all data for the current account across all tenant tables.
-- Returns JSONB with one key per table containing an array of rows.
-- Uses explicit table list to avoid dynamic SQL issues with to_jsonb()
CREATE OR REPLACE FUNCTION "public"."export_account_data"() RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint := public.current_context_id();
  v_result jsonb := '{}'::jsonb;
begin
  -- Verify an authenticated caller (not service_role). This tested
  -- `current_user = 'postgres'`, which inside a SECURITY DEFINER function
  -- OWNED BY postgres is always true -- so this export, and
  -- export_full_account_bundle which delegates to it, raised
  -- insufficient_privilege for every caller, including the Settings
  -- "download my data" button (PrivacySection.tsx). auth.uid() is the test
  -- every other function here uses and still excludes service_role, which
  -- carries no JWT.
  if auth.uid() is null then
    raise exception 'export_account_data: must be called by authenticated user'
      using errcode = 'insufficient_privilege';
  end if;

  perform public.demo_assert_same_active_run(array[v_account_id], 'account export');

  -- Explicitly list each table to avoid dynamic SQL issues
  -- This is maintainable because schema changes require migrations anyway
  SELECT jsonb_set(v_result, '{accounts}', coalesce(jsonb_agg(to_jsonb(acc)), '[]'))
  FROM public.accounts acc WHERE acc.id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{singles}', coalesce(jsonb_agg(to_jsonb(s)), '[]'))
  FROM public.singles s WHERE s.account_id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{resumes}', coalesce(jsonb_agg(to_jsonb(r)), '[]'))
  FROM public.resumes r WHERE r.account_id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{shidduchim}', coalesce(jsonb_agg(to_jsonb(sh)), '[]'))
  FROM public.shidduchim sh WHERE sh.account_id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{messages}', coalesce(jsonb_agg(to_jsonb(m)), '[]'))
  FROM public.messages m WHERE m.account_id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{references}', coalesce(jsonb_agg(to_jsonb(ref)), '[]'))
  FROM public.references ref WHERE ref.account_id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{tasks}', coalesce(jsonb_agg(to_jsonb(t)), '[]'))
  FROM public.tasks t WHERE t.account_id = v_account_id
  INTO v_result;

  -- `public.notes` has never existed; the real table is single_notes, which
  -- was otherwise absent from this export entirely.
  SELECT jsonb_set(v_result, '{single_notes}', coalesce(jsonb_agg(to_jsonb(n)), '[]'))
  FROM public.single_notes n WHERE n.account_id = v_account_id
  INTO v_result;

  -- `public.events` has never existed either. date_records is the only
  -- account-scoped table it can have meant -- the dates that actually
  -- happened -- and it is real family data, so it is exported under its own
  -- name rather than dropped.
  SELECT jsonb_set(v_result, '{date_records}', coalesce(jsonb_agg(to_jsonb(e)), '[]'))
  FROM public.date_records e WHERE e.account_id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{medical_notes}', coalesce(jsonb_agg(to_jsonb(mn)), '[]'))
  FROM public.medical_notes mn WHERE mn.account_id = v_account_id
  INTO v_result;

  -- connections/connection_invites/child_grants are scoped by their endpoint
  -- columns; none of them has an `account_id`, so each of these selected a
  -- column that does not exist. Predicates match demo_assert_empty_account.
  SELECT jsonb_set(v_result, '{connections}', coalesce(jsonb_agg(to_jsonb(c)), '[]'))
  FROM public.connections c
  WHERE c.household_account_id = v_account_id
     OR c.shadchanus_account_id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{connection_invites}', coalesce(jsonb_agg(to_jsonb(ci)), '[]'))
  FROM public.connection_invites ci
  WHERE ci.inviter_account_id = v_account_id
     OR ci.accepted_by_account_id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{child_grants}', coalesce(jsonb_agg(to_jsonb(cg)), '[]'))
  FROM public.child_grants cg
  WHERE cg.proposer_account_id = v_account_id
     OR cg.grantee_account_id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{share_links}', coalesce(jsonb_agg(to_jsonb(sl)), '[]'))
  FROM public.share_links sl WHERE sl.account_id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{outbound_share_history}', coalesce(jsonb_agg(to_jsonb(osh)), '[]'))
  FROM public.outbound_share_history osh WHERE osh.account_id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{account_members}', coalesce(jsonb_agg(to_jsonb(am)), '[]'))
  FROM public.account_members am WHERE am.account_id = v_account_id
  INTO v_result;

  -- purge_requests is keyed by single_name/single_email and notified_accounts,
  -- not by account_id, so it has no per-account projection; configuration
  -- (id, config) and cron_heartbeat (worker, last_run_at, ...) are global
  -- system tables and never were this customer's data. All three selected a
  -- nonexistent `account_id` column and are dropped rather than guessed at.

  SELECT jsonb_set(v_result, '{account_deletion_requests}', coalesce(jsonb_agg(to_jsonb(dr)), '[]'))
  FROM public.account_deletion_requests dr WHERE dr.account_id = v_account_id
  INTO v_result;

  -- Add remaining tables with account_id column
  SELECT jsonb_set(v_result, '{entity_files}', coalesce(jsonb_agg(to_jsonb(ef)), '[]'))
  FROM public.entity_files ef WHERE ef.account_id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{ai_usage}', coalesce(jsonb_agg(to_jsonb(au)), '[]'))
  FROM public.ai_usage au WHERE au.account_id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{stripe_events}', coalesce(jsonb_agg(to_jsonb(se)), '[]'))
  FROM public.stripe_events se WHERE se.account_id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{ai_parse_attempts}', coalesce(jsonb_agg(to_jsonb(apa)), '[]'))
  FROM public.ai_parse_attempts apa WHERE apa.account_id = v_account_id
  INTO v_result;

  SELECT jsonb_set(v_result, '{ai_reread_attempts}', coalesce(jsonb_agg(to_jsonb(ara)), '[]'))
  FROM public.ai_reread_attempts ara WHERE ara.account_id = v_account_id
  INTO v_result;

  RETURN v_result;
end;
$$;

-- Export files (resumes, photos, attachments) as base64-encoded bytes.
-- Returns JSONB with one key per file table containing array of {id, filename, content_base64, content_type, storage_path}.
-- Note: entity_files are stored in Supabase Storage; only metadata + storage_path are exported.
-- Resume photos have file_bytes stored directly in the database.
CREATE OR REPLACE FUNCTION "public"."export_account_files"() RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint := public.current_context_id();
  v_result jsonb := '{}'::jsonb;
  v_rows jsonb;
begin
  -- Verify an authenticated caller (not service_role). This tested
  -- `current_user = 'postgres'`, which inside a SECURITY DEFINER function
  -- OWNED BY postgres is always true -- so this export, and
  -- export_full_account_bundle which delegates to it, raised
  -- insufficient_privilege for every caller, including the Settings
  -- "download my data" button (PrivacySection.tsx). auth.uid() is the test
  -- every other function here uses and still excludes service_role, which
  -- carries no JWT.
  if auth.uid() is null then
    raise exception 'export_account_files: must be called by authenticated user'
      using errcode = 'insufficient_privilege';
  end if;

  perform public.demo_assert_same_active_run(
    array[public.current_context_id()],
    'file export'
  );

  -- Resume photos live in Supabase Storage at `path`, not as bytes in the
  -- database. resume_photos is (id, account_id, resume_id, path, uploaded_at,
  -- visibility, hidden_at) and has never had file_name, file_bytes or
  -- content_type, so this selected three columns that do not exist. SQL cannot
  -- read a Storage object, so the row is exported as path metadata in exactly
  -- the shape the entity_files branch below already uses.
  select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) into v_rows
  from (
    select
      rp.id,
      rp.path as filename,
      null::text as content_base64,
      null::text as content_type,
      rp.path as storage_path
    from public.resume_photos rp
    where rp.account_id = v_account_id
  ) t;
  v_result := jsonb_set(v_result, array['resume_photos'], v_rows);

  -- Entity files (attachments) - stored in Supabase Storage, export metadata + storage_path
  select coalesce(jsonb_agg(to_jsonb(t)), '[]'::jsonb) into v_rows
  from (
    select
      ef.id,
      ef.file_name as filename,
      null as content_base64,
      ef.mime_type as content_type,
      ef.storage_path
    from public.entity_files ef
    where ef.account_id = v_account_id
  ) t;
  v_result := jsonb_set(v_result, array['entity_files'], v_rows);

  return v_result;
end;
$$;

-- Combined export: data + files in one call.
CREATE OR REPLACE FUNCTION "public"."export_full_account_bundle"() RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_data jsonb;
  v_files jsonb;
  v_bundle jsonb;
begin
  perform public.demo_assert_same_active_run(
    array[public.current_context_id()],
    'full account export'
  );
  v_data := public.export_account_data();
  v_files := public.export_account_files();
  v_bundle := jsonb_build_object(
    'exported_at', now(),
    'account_id', public.current_context_id(),
    'data', v_data,
    'files', v_files
  );
  return v_bundle;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."fan_out_message_notifications"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_participant record;
  v_user_id uuid;
  v_email text;
  v_disabled boolean;
  v_simulated boolean;
begin
  v_simulated := public.demo_scope_is_simulated(new.account_id, new.connection_id);
  for v_participant in
    select tp.member_id
    from public.thread_participants tp
    where tp.thread_id = new.thread_id
      and tp.member_id is distinct from new.sender_member_id
  loop
    select am.user_id into v_user_id
    from public.account_members am
    where am.id = v_participant.member_id;

    if v_user_id is null then
      insert into public.message_notifications (
        account_id, connection_id, message_id, recipient_member_id, channel, status, error, simulated, sent_at
      )
      values (
        new.account_id, new.connection_id, new.id, v_participant.member_id, 'email',
        case when v_simulated then 'sent' else 'skipped' end,
        case when v_simulated then 'simulated demo delivery'
          else 'recipient membership has no accepted login (account_members.user_id is null)' end,
        v_simulated,
        case when v_simulated then now() else null end
      )
      on conflict (message_id, recipient_member_id, channel) do nothing;
    else
      select m.email::text, m.disabled into v_email, v_disabled
      from public.members m
      where m.user_id = v_user_id;

      if v_email is null or v_disabled then
        insert into public.message_notifications (
          account_id, connection_id, message_id, recipient_member_id, channel, status, error, simulated, sent_at
        )
        values (
          new.account_id, new.connection_id, new.id, v_participant.member_id, 'email',
          case when v_simulated then 'sent' else 'failed' end,
          case when v_simulated then 'simulated demo delivery'
            else case
              when v_email is null then 'no public.members row for this login'
              else 'recipient member is disabled'
            end
          end,
          v_simulated,
          case when v_simulated then now() else null end
        )
        on conflict (message_id, recipient_member_id, channel) do nothing;
      else
        insert into public.message_notifications (
          account_id, connection_id, message_id, recipient_member_id, channel, status, recipient_email, simulated, sent_at
        )
        values (
          new.account_id, new.connection_id, new.id, v_participant.member_id, 'email',
          case when v_simulated then 'sent' else 'pending' end,
          v_email,
          v_simulated,
          case when v_simulated then now() else null end
        )
        on conflict (message_id, recipient_member_id, channel) do nothing;
      end if;
    end if;

    if exists (
      select 1 from public.push_subscriptions ps
      where ps.member_id = v_participant.member_id
    ) then
      insert into public.message_notifications (
        account_id, connection_id, message_id, recipient_member_id, channel, status, simulated, sent_at
      )
      values (
        new.account_id, new.connection_id, new.id, v_participant.member_id, 'push',
        case when v_simulated then 'sent' else 'pending' end,
        v_simulated,
        case when v_simulated then now() else null end
      )
      on conflict (message_id, recipient_member_id, channel) do nothing;
    end if;
  end loop;

  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."force_reclaim_ai_parse_attempt"("p_account_id" bigint, "p_attempt_id" bigint) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_generation bigint;
begin
  update public.ai_parse_attempts
     set status = 'in_progress', started_at = now(), result = null, generation = generation + 1
   where id = p_attempt_id
     and account_id = p_account_id
     and status = 'completed'
  returning generation into v_generation;

  if found then
    return jsonb_build_object('outcome', 'reclaimed', 'generation', v_generation);
  end if;

  return jsonb_build_object('outcome', 'not_reclaimable');
end;
$$;

CREATE OR REPLACE FUNCTION "public"."get_invite_preview"("p_token" "uuid") RETURNS TABLE("email" "text", "account_name" "text", "role" "text", "status" "text", "expires_at" timestamp with time zone)
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select
    i.email,
    a.name as account_name,
    i.role,
    case
      when i.status = 'pending' and i.expires_at < now() then 'expired'
      else i.status
    end as status,
    i.expires_at
  from public.invites i
  join public.accounts a on a.id = i.account_id
  where i.token = p_token;
$$;

-- Get all tenant tables that have an account_id column.
-- This derives the export scope from the schema rather than hardcoding.
CREATE OR REPLACE FUNCTION "public"."get_tenant_tables"() RETURNS TABLE("table_name" "text", "column_name" "text")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  return query
  select c.relname::text as table_name, a.attname::text as column_name
  from pg_class c
  join pg_attribute a on a.attrelid = c.oid
  join pg_namespace n on n.oid = c.relnamespace
  where n.nspname = 'public'
    and c.relkind = 'r'
    and a.attname = 'account_id'
    and a.attnum > 0
    and not a.attisdropped
    and c.relname not in (
      'subscription', 'ai_usage', 'stripe_events', 'ai_parse_attempts', 'ai_reread_attempts',
      'cron_heartbeat', 'configuration', 'entity_files'
    )
  order by c.relname;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."guard_persona_removal"("p_membership_id" bigint, "p_account_id" bigint) RETURNS "void"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  v_has_other_member boolean;
begin
  select exists (
    select 1 from public.account_members
    where account_id = p_account_id and status = 'active' and id <> p_membership_id
  ) into v_has_other_member;

  -- Was `account_has_domain_data()`, which is a strictly weaker question:
  -- an account holding only a listing, an invite, a subscription or a private
  -- thread passed it, got its last membership archived, and became an
  -- unreachable orphan. account_is_disposable() is the SAME predicate
  -- dispose_orphaned_account() uses, so the two outcomes are exhaustive --
  -- either this refuses (the account stays reachable) or the caller can
  -- delete it. There is no third state, which is what makes the no-orphan
  -- invariant satisfiable rather than merely asserted.
  if not v_has_other_member and not public.account_is_disposable(p_account_id) then
    raise exception 'cannot remove your last active membership of this account'
      using errcode = 'check_violation';
  end if;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."age_affirmation_pending"() RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  -- Whether this login still owes the 18+ affirmation.
  --
  -- True only when there is a members row to record it ON and that row has
  -- never been affirmed. An unauthenticated caller, or one with no members
  -- row, gets FALSE: an affirmation we could not record is one we must not
  -- pretend to hold, and blocking on it would strand the caller in a screen
  -- whose only button cannot succeed.
  select exists (
    select 1 from public.members
    where user_id = auth.uid() and age_affirmed_at is null
  );
$$;

CREATE OR REPLACE FUNCTION "public"."affirm_age"() RETURNS timestamp with time zone
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_user_id uuid := auth.uid();
  v_affirmed_at timestamp with time zone;
begin
  -- Records the 18+ affirmation for the calling login, once.
  --
  -- SECURITY DEFINER because `authenticated` holds no UPDATE policy on
  -- `members` (05_policies.sql grants it self-READ only), and because this
  -- must write exactly one column of exactly one row — the caller's. The
  -- account id is never a parameter: it is `auth.uid()`, so there is no shape
  -- of this call that can affirm on somebody else's behalf.
  --
  -- Idempotent by `coalesce`: a double-submit, a retried request, or a second
  -- tab all return the ORIGINAL timestamp rather than moving it forward. When
  -- this was asked matters — overwriting it would quietly rewrite the record
  -- of consent every time the caller signed in.
  if v_user_id is null then
    raise exception 'affirm_age requires an authenticated caller'
      using errcode = 'insufficient_privilege';
  end if;

  -- `clock_timestamp()`, not `now()`: `now()` is the TRANSACTION timestamp, so
  -- two calls inside one transaction return the same value and the
  -- idempotence above becomes unobservable — a test cannot tell `coalesce`
  -- from a plain overwrite, which is exactly what the fail-first check on
  -- supabase/tests/age_affirmation.sql caught. Wall-clock at the moment of
  -- the call is also the more accurate thing to record for a consent.
  update public.members
  set age_affirmed_at = coalesce(age_affirmed_at, clock_timestamp())
  where user_id = v_user_id
  returning age_affirmed_at into v_affirmed_at;

  if v_affirmed_at is null then
    -- handle_new_user() creates this row on every signup, so its absence is
    -- a broken invariant, not a state to paper over.
    raise exception 'affirm_age found no member record for this login'
      using errcode = 'check_violation';
  end if;

  return v_affirmed_at;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."handle_new_user"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  member_count int;
begin
  select count(id) into member_count
  from public.members;

  insert into public.members (first_name, last_name, email, user_id, administrator)
  values (
    coalesce(
      nullif(new.raw_user_meta_data ->> 'first_name', ''),
      nullif(new.raw_user_meta_data -> 'custom_claims' ->> 'first_name', ''),
      nullif(new.raw_user_meta_data ->> 'given_name', ''),
      nullif(split_part(coalesce(new.raw_user_meta_data ->> 'full_name', new.raw_user_meta_data ->> 'name', ''), ' ', 1), ''),
      'Pending'),
    coalesce(
      nullif(new.raw_user_meta_data ->> 'last_name', ''),
      nullif(new.raw_user_meta_data -> 'custom_claims' ->> 'last_name', ''),
      nullif(new.raw_user_meta_data ->> 'family_name', ''),
      case when position(' ' in coalesce(new.raw_user_meta_data ->> 'full_name', new.raw_user_meta_data ->> 'name', '')) > 0
           then substr(coalesce(new.raw_user_meta_data ->> 'full_name', new.raw_user_meta_data ->> 'name'), position(' ' in coalesce(new.raw_user_meta_data ->> 'full_name', new.raw_user_meta_data ->> 'name')) + 1)
      end,
      'Pending'),
    new.email,
    new.id,
    case when member_count > 0 then FALSE else TRUE end
  );

  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."handle_update_user"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  update public.members
  set
    first_name = coalesce(
      nullif(new.raw_user_meta_data ->> 'first_name', ''),
      nullif(new.raw_user_meta_data -> 'custom_claims' ->> 'first_name', ''),
      nullif(new.raw_user_meta_data ->> 'given_name', ''),
      nullif(split_part(coalesce(new.raw_user_meta_data ->> 'full_name', new.raw_user_meta_data ->> 'name', ''), ' ', 1), ''),
      'Pending'),
    last_name = coalesce(
      nullif(new.raw_user_meta_data ->> 'last_name', ''),
      nullif(new.raw_user_meta_data -> 'custom_claims' ->> 'last_name', ''),
      nullif(new.raw_user_meta_data ->> 'family_name', ''),
      case when position(' ' in coalesce(new.raw_user_meta_data ->> 'full_name', new.raw_user_meta_data ->> 'name', '')) > 0
           then substr(coalesce(new.raw_user_meta_data ->> 'full_name', new.raw_user_meta_data ->> 'name'), position(' ' in coalesce(new.raw_user_meta_data ->> 'full_name', new.raw_user_meta_data ->> 'name')) + 1)
      end,
      'Pending'),
    email = new.email
  where user_id = new.id;

  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."hide_resume_photo"("p_photo_id" bigint) RETURNS SETOF "public"."resume_photos"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
begin
  v_account_id := public.current_context_id();

  if not exists (
    select 1 from public.resume_photos p
    where p.id = p_photo_id and p.account_id = v_account_id
  ) then
    raise exception 'photo % not found in current account', p_photo_id;
  end if;

  if v_account_id is null or auth.uid() is null
     or public.current_member_role() not in ('parent_admin', 'self_manager', 'helper', 'shadchan') then
    raise exception 'photo changes are not available to this role'
      using errcode = 'insufficient_privilege';
  end if;

  return query
  update public.resume_photos
  set hidden_at = now()
  where id = p_photo_id and account_id = v_account_id
  returning *;
end;
$$;

CREATE OR REPLACE FUNCTION public.restore_resume_photo(p_photo_id bigint)
RETURNS SETOF public.resume_photos
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO ''
AS $function$
declare
  v_account_id bigint := public.current_context_id();
begin
  if not exists (
    select 1 from public.resume_photos p
    where p.id = p_photo_id and p.account_id = v_account_id
  ) then
    raise exception 'photo % not found in current account', p_photo_id
      using errcode = 'P0002';
  end if;

  if v_account_id is null or auth.uid() is null
     or public.current_member_role() not in ('parent_admin', 'self_manager', 'helper', 'shadchan') then
    raise exception 'photo changes are not available to this role'
      using errcode = 'insufficient_privilege';
  end if;

  return query
  update public.resume_photos
  set hidden_at = null
  where id = p_photo_id and account_id = v_account_id
  returning *;
end;
$function$;

CREATE OR REPLACE FUNCTION "public"."identity_name_key"("p_input" "text") RETURNS "text"
    LANGUAGE "plpgsql" IMMUTABLE
    SET "search_path" TO ''
    AS $$
declare
  v_norm text;
  v_token text;
  v_out text[] := array[]::text[];
begin
  v_norm := public.normalize_identity_text(p_input);
  if v_norm is null then
    return null;
  end if;

  -- Hebrew final forms fold to their medial forms.
  v_norm := translate(v_norm, 'ךםןףץ', 'כמנפצ');

  foreach v_token in array string_to_array(v_norm, ' ') loop
    if v_token = '' then
      continue;
    end if;

    -- Honorifics are dropped from the KEY only. "Rabbi Chaim Cohen" and
    -- "Haim Cohen" are the same person, but their exact normalized names still
    -- differ — which is right, because the key is the fuzzy signal and
    -- name_*_norm stays the strict one.
    if v_token in (
      'rabbi', 'rav', 'harav', 'reb', 'rebbetzin', 'rebbitzen', 'rebetzin',
      'rabanit', 'harabanit', 'morah', 'mr', 'mrs', 'ms', 'miss', 'dr', 'prof',
      'הרב', 'רב', 'רבי', 'מרת', 'הרבנית'
    ) then
      continue;
    end if;

    v_token := case v_token
      when 'moishe' then 'moshe' when 'moses' then 'moshe' when 'moshy' then 'moshe'
      when 'yakov' then 'yaakov' when 'yankel' then 'yaakov' when 'jacob' then 'yaakov'
      when 'kobi' then 'yaakov'
      when 'haim' then 'chaim' when 'hyman' then 'chaim'
      when 'yitzchok' then 'yitzchak' when 'itzhak' then 'yitzchak' when 'itzik' then 'yitzchak'
      when 'isaac' then 'yitzchak' when 'yitz' then 'yitzchak'
      when 'abraham' then 'avraham' when 'avrohom' then 'avraham' when 'avi' then 'avraham'
      when 'abe' then 'avraham'
      when 'yossi' then 'yosef' when 'joseph' then 'yosef' when 'yoseph' then 'yosef'
      when 'shloime' then 'shlomo' when 'solomon' then 'shlomo' when 'shloimy' then 'shlomo'
      when 'dovid' then 'david' when 'dovi' then 'david' when 'duvid' then 'david'
      when 'shmuly' then 'shmuel' when 'samuel' then 'shmuel'
      when 'mendy' then 'menachem' when 'mendel' then 'menachem'
      when 'motty' then 'mordechai' when 'mordche' then 'mordechai' when 'motti' then 'mordechai'
      when 'benjamin' then 'binyamin' when 'binyomin' then 'binyamin' when 'benny' then 'binyamin'
      when 'ephraim' then 'efraim' when 'efrayim' then 'efraim'
      when 'zvi' then 'tzvi' when 'hershel' then 'tzvi' when 'hirsch' then 'tzvi'
      when 'rivky' then 'rivka' when 'rebecca' then 'rivka' when 'rifka' then 'rivka'
      when 'sara' then 'sarah' when 'suri' then 'sarah' when 'sori' then 'sarah'
      when 'estee' then 'esther' when 'esti' then 'esther' when 'ester' then 'esther'
      when 'hana' then 'chana' when 'hannah' then 'chana' when 'chani' then 'chana'
      when 'lea' then 'leah' when 'leiah' then 'leah'
      when 'miri' then 'miriam' when 'mimi' then 'miriam'
      when 'rochel' then 'rachel' when 'ruchi' then 'rachel' when 'ruchy' then 'rachel'
      when 'debbie' then 'devorah' when 'dvora' then 'devorah' when 'devora' then 'devorah'
      when 'malky' then 'malka' when 'malkie' then 'malka'
      when 'shaindy' then 'shaindel' when 'shaindi' then 'shaindel'
      else v_token
    end;

    -- Transliteration digraph folding (order matters: digraphs before letters).
    v_token := replace(v_token, 'tz', 'z');
    v_token := replace(v_token, 'ts', 'z');
    v_token := replace(v_token, 'ch', 'h');
    v_token := replace(v_token, 'kh', 'h');
    v_token := replace(v_token, 'ph', 'f');
    v_token := replace(v_token, 'ck', 'k');
    v_token := replace(v_token, 'q', 'k');
    v_token := replace(v_token, 'c', 'k');
    v_token := replace(v_token, 'w', 'v');
    v_token := replace(v_token, 'x', 'ks');

    -- Drop non-initial vowels, then collapse repeated letters.
    v_token := left(v_token, 1) || regexp_replace(substr(v_token, 2), '[aeiouy]', '', 'g');
    v_token := regexp_replace(v_token, '(.)\1+', '\1', 'g');

    if v_token <> '' then
      v_out := v_out || v_token;
    end if;
  end loop;

  if array_length(v_out, 1) is null then
    return null;
  end if;

  return array_to_string(v_out, ' ');
end;
$$;

CREATE OR REPLACE FUNCTION "public"."is_deliverable_member"("p_member_id" bigint, "p_account_id" bigint) RETURNS boolean
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select exists (
    select 1
    from public.members m
      join public.account_members am on am.user_id = m.user_id
    where m.id = p_member_id
      and am.account_id = p_account_id
      and am.status = 'active'
      and m.disabled = false
  );
$$;

CREATE OR REPLACE FUNCTION "public"."is_invite_capable_role"("p_role" "text") RETURNS boolean
    LANGUAGE "sql" IMMUTABLE
    SET "search_path" TO ''
    AS $$
  select p_role in ('parent_admin', 'self_manager', 'shadchan');
$$;

CREATE OR REPLACE FUNCTION "public"."is_owning_membership_role"("p_role" "text") RETURNS boolean
    LANGUAGE "sql" IMMUTABLE
    SET "search_path" TO ''
    AS $$
  select p_role in ('parent_admin', 'self_manager');
$$;

CREATE OR REPLACE FUNCTION "public"."is_single_visible_state"("s" "public"."pipeline_state") RETURNS boolean
    LANGUAGE "plpgsql" IMMUTABLE
    SET "search_path" TO ''
    AS $$
begin
  case s
    when 'look_into' then return true;
    when 'yes' then return true;
    when 'unsure' then return true;
    when 'new' then return false;
    when 'not_sure' then return false;
    when 'for_sure_not' then return false;
    when 'no' then return false;
    else
      raise exception 'unclassified pipeline_state in single-visibility policy: %', s;
  end case;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."link_reference_to_shidduch"("p_reference_id" bigint, "p_shidduchim_id" bigint, "p_relationship_override" "text" DEFAULT NULL::"text") RETURNS SETOF "public"."reference_links"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_existing_id bigint;
  v_new_id bigint;
begin
  v_account_id := public.current_context_id();

  if not exists (
    select 1 from public."references" r
    where r.id = p_reference_id and r.account_id = v_account_id
  ) then
    raise exception 'reference % not found in current account', p_reference_id;
  end if;

  if not exists (
    select 1 from public.shidduchim s
    where s.id = p_shidduchim_id and s.account_id = v_account_id
  ) then
    raise exception 'shidduch % not found in current account', p_shidduchim_id;
  end if;

  select rl.id into v_existing_id
  from public.reference_links rl
  where rl.reference_id = p_reference_id
    and rl.shidduchim_id = p_shidduchim_id
    and rl.account_id = v_account_id
  limit 1;

  if v_existing_id is not null then
    return query select * from public.reference_links where id = v_existing_id;
    return;
  end if;

  insert into public.reference_links (
    account_id, reference_id, shidduchim_id, call_status, relationship_override
  ) values (
    v_account_id, p_reference_id, p_shidduchim_id, 'not_started', p_relationship_override
  )
  returning id into v_new_id;

  insert into public.interactions (
    account_id, target_type, target_id, scope, reference_link_id, kind, body, metadata
  ) values (
    v_account_id, 'reference', p_reference_id, 'shidduch', v_new_id, 'link_created',
    null, jsonb_build_object('shidduchim_id', p_shidduchim_id)
  );

  return query select * from public.reference_links where id = v_new_id;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."lock_listing_on_single_withdrawal"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if old.listing_type = 'single' then
    if exists (
      select 1
      from public.account_members am
        join public.singles s on s.member_id = am.id
      where am.account_id = old.account_id
        and am.user_id = auth.uid()
        and am.role = 'single'
        and s.id = old.single_id
    ) then
      insert into public.listing_withdrawal_locks (account_id, single_id)
        values (old.account_id, old.single_id)
        on conflict (single_id) do nothing;
    end if;
  end if;
  return old;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."log_reference_call"("p_reference_link_id" bigint, "p_call_status" "text" DEFAULT NULL::"text", "p_what_they_said" "text" DEFAULT NULL::"text", "p_source" "text" DEFAULT 'manual'::"text") RETURNS SETOF "public"."reference_links"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_link public.reference_links;
  v_member_id bigint;
  v_entry jsonb;
begin
  v_account_id := public.current_context_id();

  select * into v_link
  from public.reference_links rl
  where rl.id = p_reference_link_id and rl.account_id = v_account_id;

  if not found then
    raise exception 'reference link % not found in current account', p_reference_link_id;
  end if;

  if p_call_status is not null and p_call_status not in
    ('not_started', 'answered', 'no_answer', 'call_back', 'they_will_call_back') then
    raise exception 'invalid call status: %', p_call_status using errcode = 'check_violation';
  end if;

  if p_source not in ('manual', 'assistant') then
    raise exception 'invalid call log source: %', p_source using errcode = 'check_violation';
  end if;

  -- The log is append-only and lives in a jsonb column, so an unbounded note
  -- grows the row without limit on every call. 20k characters is far more than
  -- anyone types mid-call and keeps a single link's log bounded.
  if length(coalesce(p_what_they_said, '')) > 20000 then
    raise exception 'call note is too long (% characters, limit 20000)', length(p_what_they_said)
      using errcode = 'check_violation';
  end if;

  v_member_id := public.current_member_id();

  v_entry := jsonb_build_object(
    'at', to_char(now() at time zone 'utc', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'),
    'call_status', coalesce(p_call_status, v_link.call_status),
    'text', p_what_they_said,
    'source', p_source,
    'member_id', v_member_id
  );

  update public.reference_links rl
  set call_status = coalesce(p_call_status, rl.call_status),
      what_they_said = coalesce(nullif(p_what_they_said, ''), rl.what_they_said),
      conversation_log = coalesce(rl.conversation_log, '[]'::jsonb) || jsonb_build_array(v_entry)
  where rl.id = p_reference_link_id;

  insert into public.interactions (
    account_id, target_type, target_id, scope, reference_link_id, actor_member_id, kind, body, metadata
  ) values (
    v_account_id, 'reference', v_link.reference_id, 'shidduch', p_reference_link_id, v_member_id,
    'call_logged', nullif(p_what_they_said, ''),
    jsonb_build_object(
      'call_status', coalesce(p_call_status, v_link.call_status),
      'shidduchim_id', v_link.shidduchim_id,
      'source', p_source
    )
  );

  return query select * from public.reference_links where id = p_reference_link_id;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."mark_thread_read"("p_thread_id" bigint) RETURNS "public"."thread_participants"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_participant public.thread_participants;
begin
  update public.thread_participants tp
  set last_read_at = now()
  where tp.member_id = public.current_member_id()
    and tp.thread_id = p_thread_id
  returning tp.* into v_participant;

  return v_participant;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."match_identity"("p_target_type" "text", "p_name_en" "text" DEFAULT NULL::"text", "p_name_he" "text" DEFAULT NULL::"text", "p_phone" "text" DEFAULT NULL::"text", "p_parents" "text" DEFAULT NULL::"text", "p_seminary" "text" DEFAULT NULL::"text", "p_shul" "text" DEFAULT NULL::"text", "p_location" "text" DEFAULT NULL::"text", "p_exclude_target_id" bigint DEFAULT NULL::bigint) RETURNS TABLE("target_id" bigint, "confidence" numeric, "deciding_facts" "jsonb")
    LANGUAGE "plpgsql" STABLE
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_name_en_norm text;
  v_name_he_norm text;
  v_name_en_key text;
  v_name_he_key text;
  v_phone_norm text;
  v_parents_norm text;
  v_seminary_norm text;
  v_shul_norm text;
  v_location_norm text;
begin
  if p_target_type not in ('reference', 'shidduch', 'date_record') then
    raise exception 'unknown identity target_type: %', p_target_type
      using errcode = 'check_violation';
  end if;

  v_account_id := public.current_context_id();
  if v_account_id is null then
    return;
  end if;

  v_name_en_norm := public.normalize_identity_text(p_name_en);
  v_name_he_norm := public.normalize_identity_text(p_name_he);
  v_name_en_key := public.identity_name_key(p_name_en);
  v_name_he_key := public.identity_name_key(p_name_he);
  v_phone_norm := public.normalize_phone(p_phone);
  v_parents_norm := public.normalize_identity_text(p_parents);
  v_seminary_norm := public.normalize_identity_text(p_seminary);
  v_shul_norm := public.normalize_identity_text(p_shul);
  v_location_norm := public.normalize_identity_text(p_location);

  -- Nothing identifying was supplied: no candidates, no guessing.
  if v_phone_norm is null and v_name_en_norm is null and v_name_he_norm is null then
    return;
  end if;

  return query
  with scored as (
    select
      s.target_id as sig_target_id,
      (v_phone_norm is not null and s.phone_norm = v_phone_norm) as phone_hit,
      (
        (v_name_en_norm is not null and s.name_en_norm = v_name_en_norm)
        or (v_name_he_norm is not null and s.name_he_norm = v_name_he_norm)
      ) as name_exact,
      (
        (v_name_en_key is not null and s.name_en_key = v_name_en_key)
        or (v_name_he_key is not null and s.name_he_key = v_name_he_key)
      ) as name_variant,
      (v_parents_norm is not null and s.parents_norm = v_parents_norm) as parents_hit,
      (v_seminary_norm is not null and s.seminary_norm = v_seminary_norm) as seminary_hit,
      (v_shul_norm is not null and s.shul_norm = v_shul_norm) as shul_hit,
      (v_location_norm is not null and s.location_norm = v_location_norm) as location_hit
    from public.identity_signals s
    left join public.shidduchim candidate
      on p_target_type = 'shidduch'
     and candidate.id = s.target_id
    where s.account_id = v_account_id
      and s.target_type = p_target_type
      and (p_exclude_target_id is null or s.target_id <> p_exclude_target_id)
      and (
        p_target_type <> 'shidduch'
        or (
          candidate.id is not null
          and candidate.archived_at is null
          and not coalesce(public.shidduch_has_known_halachic_conflict(
            candidate.single_id,
            candidate.person_gender,
            candidate.kohen_status,
            candidate.marital_status
          ), false)
        )
      )
  ),
  weighted as (
    select
      sc.*,
      (sc.parents_hit::int + sc.seminary_hit::int + sc.shul_hit::int + sc.location_hit::int) as corroborators
    from scored sc
  )
  select
    w.sig_target_id,
    case
      when w.phone_hit and (w.name_exact or w.name_variant) then 0.98
      when w.phone_hit then 0.90
      when w.name_exact and w.corroborators >= 2 then 0.85
      when w.name_exact and w.corroborators = 1 then 0.75
      when w.name_variant and w.corroborators >= 2 then 0.70
      when w.name_variant and w.corroborators = 1 then 0.60
    end::numeric,
    (
      select coalesce(jsonb_agg(f.fact), '[]'::jsonb)
      from (
        select jsonb_build_object('signal', 'phone', 'detail', 'phone number matches exactly') as fact
          where w.phone_hit
        union all
        select jsonb_build_object('signal', 'name', 'detail', 'name matches exactly')
          where w.name_exact
        union all
        select jsonb_build_object('signal', 'name', 'detail', 'name matches as a Hebrew/English spelling variant')
          where w.name_variant and not w.name_exact
        union all
        select jsonb_build_object('signal', 'parents', 'detail', 'same parents')
          where w.parents_hit
        union all
        select jsonb_build_object('signal', 'school', 'detail', 'same school or seminary')
          where w.seminary_hit
        union all
        select jsonb_build_object('signal', 'shul', 'detail', 'same shul')
          where w.shul_hit
        union all
        select jsonb_build_object('signal', 'location', 'detail', 'same location')
          where w.location_hit
      ) f
    )
  from weighted w
  where w.phone_hit
     or ((w.name_exact or w.name_variant) and w.corroborators >= 1)
  order by 2 desc, 1 asc
  limit 10;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."match_reference_on_entry"("p_name_en" "text" DEFAULT NULL::"text", "p_name_he" "text" DEFAULT NULL::"text", "p_phone" "text" DEFAULT NULL::"text", "p_school" "text" DEFAULT NULL::"text", "p_exclude_id" bigint DEFAULT NULL::bigint) RETURNS TABLE("reference_id" bigint, "confidence" numeric, "deciding_facts" "jsonb", "name_en" "text", "name_he" "text", "phone" "text", "relationship" "text", "school" "text", "grad_year" integer, "linked_shidduchim_count" bigint)
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select
    m.target_id,
    m.confidence,
    m.deciding_facts,
    r.name_en,
    r.name_he,
    r.phone,
    r.relationship,
    r.school,
    r.grad_year,
    (
      select count(distinct rl.shidduchim_id)
      from public.reference_links rl
      where rl.reference_id = r.id and rl.shidduchim_id is not null
    )
  from public.match_identity(
    'reference', p_name_en, p_name_he, p_phone, null, p_school, null, null, p_exclude_id
  ) m
  join public."references" r on r.id = m.target_id
  order by m.confidence desc, r.id asc;
$$;

CREATE OR REPLACE FUNCTION "public"."merge_references"("p_loser_id" bigint, "p_winner_id" bigint, "p_resolutions" "jsonb" DEFAULT '{}'::"jsonb") RETURNS bigint
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_collision record;
  v_resolution text;
  v_member_id bigint;
begin
  if p_loser_id = p_winner_id then
    raise exception 'cannot merge a reference into itself' using errcode = 'check_violation';
  end if;

  v_account_id := public.current_context_id();

  if not exists (
    select 1 from public."references" r
    where r.id = p_loser_id and r.account_id = v_account_id
  ) then
    raise exception 'reference % not found in current account', p_loser_id;
  end if;

  if not exists (
    select 1 from public."references" r
    where r.id = p_winner_id and r.account_id = v_account_id
  ) then
    raise exception 'reference % not found in current account', p_winner_id;
  end if;

  v_member_id := public.current_member_id();

  for v_collision in
    select
      l.id as loser_link_id,
      w.id as winner_link_id,
      l.shidduchim_id,
      l.call_status as loser_call_status,
      l.what_they_said as loser_what_they_said,
      l.conversation_log as loser_conversation_log,
      w.call_status as winner_call_status,
      w.what_they_said as winner_what_they_said
    from public.reference_links l
      join public.reference_links w
        on w.reference_id = p_winner_id
       and w.shidduchim_id = l.shidduchim_id
       and w.account_id = v_account_id
    where l.reference_id = p_loser_id
      and l.account_id = v_account_id
      and l.shidduchim_id is not null
  loop
    v_resolution := p_resolutions ->> v_collision.shidduchim_id::text;

    if v_resolution is null then
      raise exception
        'unresolved merge conflict: both references are linked to shidduch %. Choose which call log to keep before merging.',
        v_collision.shidduchim_id
        using errcode = 'check_violation';
    end if;

    if v_resolution not in ('winner', 'loser', 'both') then
      raise exception 'invalid merge resolution % for shidduch %', v_resolution, v_collision.shidduchim_id
        using errcode = 'check_violation';
    end if;

    -- Whatever is not kept as the live call log is preserved as an interaction.
    if v_resolution = 'winner' then
      insert into public.interactions (
        account_id, target_type, target_id, scope, reference_link_id, actor_member_id, kind, body, metadata
      ) values (
        v_account_id, 'reference', p_winner_id, 'shidduch', v_collision.winner_link_id, v_member_id, 'merge',
        v_collision.loser_what_they_said,
        jsonb_build_object(
          'reason', 'duplicate reference merged; superseded call log preserved',
          'shidduchim_id', v_collision.shidduchim_id,
          'call_status', v_collision.loser_call_status,
          'conversation_log', coalesce(v_collision.loser_conversation_log, '[]'::jsonb)
        )
      );

    elsif v_resolution = 'loser' then
      insert into public.interactions (
        account_id, target_type, target_id, scope, reference_link_id, actor_member_id, kind, body, metadata
      ) values (
        v_account_id, 'reference', p_winner_id, 'shidduch', v_collision.winner_link_id, v_member_id, 'merge',
        v_collision.winner_what_they_said,
        jsonb_build_object(
          'reason', 'duplicate reference merged; superseded call log preserved',
          'shidduchim_id', v_collision.shidduchim_id,
          'call_status', v_collision.winner_call_status
        )
      );

      update public.reference_links w
      set call_status = v_collision.loser_call_status,
          what_they_said = v_collision.loser_what_they_said,
          conversation_log = coalesce(w.conversation_log, '[]'::jsonb)
            || coalesce(v_collision.loser_conversation_log, '[]'::jsonb)
      where w.id = v_collision.winner_link_id;

    else
      update public.reference_links w
      set conversation_log = coalesce(w.conversation_log, '[]'::jsonb)
            || coalesce(v_collision.loser_conversation_log, '[]'::jsonb),
          what_they_said = concat_ws(
            E'\n\n', nullif(w.what_they_said, ''), nullif(v_collision.loser_what_they_said, '')
          )
      where w.id = v_collision.winner_link_id;

      insert into public.interactions (
        account_id, target_type, target_id, scope, reference_link_id, actor_member_id, kind, body, metadata
      ) values (
        v_account_id, 'reference', p_winner_id, 'shidduch', v_collision.winner_link_id, v_member_id, 'merge',
        v_collision.loser_what_they_said,
        jsonb_build_object(
          'reason', 'duplicate reference merged; both call logs kept',
          'shidduchim_id', v_collision.shidduchim_id,
          'call_status', v_collision.loser_call_status
        )
      );
    end if;

    -- Re-home the losing link's interactions, then drop the duplicate link.
    perform public.rehome_reference_link_interactions(
      v_collision.loser_link_id, v_collision.winner_link_id
    );

    delete from public.reference_links where id = v_collision.loser_link_id;
  end loop;

  -- Non-colliding links, the whole timeline, and every reminder move across.
  update public.reference_links rl
  set reference_id = p_winner_id
  where rl.reference_id = p_loser_id and rl.account_id = v_account_id;

  perform public.rehome_reference_interactions(p_loser_id, p_winner_id);

  update public.tasks t
  set target_id = p_winner_id
  where t.target_type = 'reference' and t.target_id = p_loser_id and t.account_id = v_account_id;

  -- The loser's identity_signals row is removed by purge_polymorphic_dependents
  -- when the row below is deleted, so the matcher never points at a dead id.
  -- Account-scoped: it names no shidduch and carries no candid content, only the
  -- fact that two records became one.
  insert into public.interactions (
    account_id, target_type, target_id, scope, actor_member_id, kind, body, metadata
  ) values (
    v_account_id, 'reference', p_winner_id, 'account', v_member_id, 'merge', null,
    jsonb_build_object('merged_from_reference_id', p_loser_id)
  );

  delete from public."references" where id = p_loser_id and account_id = v_account_id;

  return p_winner_id;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."misrouted_channel_items"() RETURNS bigint
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_count bigint;
begin
  select count(*) into v_count
  from public.inbox_items
  where account_id = public.current_context_id()
    and (
      source = 'shadchan' and connection_id is null
      or source in ('email', 'whatsapp', 'sms') and sender_needs_confirmation
    );
  return v_count;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."my_contexts"() RETURNS TABLE("account_id" bigint, "kind" "text", "name" "text", "role" "text", "is_active" boolean, "is_demo" boolean)
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select
    am.account_id,
    a.kind,
    a.name,
    am.role,
    coalesce(am.account_id = public.current_context_id(), false) as is_active,
    public.demo_account_is_previewable(am.account_id) as is_demo
  from public.account_members am
  join public.accounts a on a.id = am.account_id
  where am.user_id = auth.uid() and am.status = 'active';
$$;

CREATE OR REPLACE FUNCTION "public"."my_personas"() RETURNS TABLE("persona" "text", "account_id" bigint, "account_kind" "text", "role" "text")
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select 'shadchan'::text as persona, am.account_id, a.kind as account_kind, am.role
  from public.account_members am
  join public.accounts a on a.id = am.account_id
  where am.user_id = auth.uid() and am.status = 'active' and am.role = 'shadchan'

  union all

  select 'parent'::text, am.account_id, a.kind, am.role
  from public.account_members am
  join public.accounts a on a.id = am.account_id
  where am.user_id = auth.uid() and am.status = 'active' and am.role = 'parent_admin'

  union all

  -- Story 2.5: `s.status = 'active'` excludes a single remove_persona() has
  -- archived — without it, an archived single would still report as a held
  -- persona forever (the row still satisfies `s.member_id = am.id`), which
  -- would both re-suppress onboarding (AD-19/AC-8) and leave the Settings
  -- checklist showing the persona as still ticked right after removing it.
  select 'single'::text, am.account_id, a.kind, am.role
  from public.singles s
  join public.account_members am on am.id = s.member_id
  join public.accounts a on a.id = am.account_id
  where am.user_id = auth.uid()
    and am.status = 'active'
    and s.status = 'active'
    and (am.role = 'single' or public.is_owning_membership_role(am.role));
$$;

CREATE OR REPLACE FUNCTION "public"."get_demo_onboarding_state"() RETURNS TABLE("state" text, "account_id" bigint, "attempts" integer)
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select state, account_id, attempts
  from public.demo_onboarding_intents
  where user_id = auth.uid()
  limit 1;
$$;

CREATE OR REPLACE FUNCTION "public"."normalize_identity_text"("p_input" "text") RETURNS "text"
    LANGUAGE "sql" IMMUTABLE
    SET "search_path" TO ''
    AS $$
  select nullif(
    trim(
      regexp_replace(
        regexp_replace(
          translate(
            lower(regexp_replace(coalesce(p_input, ''), '[֑-ׇ]', '', 'g')),
            'áàâäãåéèêëíìîïóòôöõúùûüñçýÿœæ',
            'aaaaaaeeeeiiiiooooouuuuncyyoa'
          ),
          '[^a-z0-9א-ת ]', ' ', 'g'
        ),
        '\s+', ' ', 'g'
      )
    ),
    ''
  );
$$;

CREATE OR REPLACE FUNCTION "public"."normalize_phone"("p_input" "text") RETURNS "text"
    LANGUAGE "plpgsql" IMMUTABLE
    SET "search_path" TO ''
    AS $$
declare
  v_digits text;
begin
  v_digits := regexp_replace(coalesce(p_input, ''), '[^0-9]', '', 'g');
  if v_digits = '' then
    return null;
  end if;

  if left(v_digits, 2) = '00' then
    v_digits := substr(v_digits, 3);
  end if;

  if left(v_digits, 3) = '972' then
    v_digits := substr(v_digits, 4);
  elsif length(v_digits) = 11 and left(v_digits, 1) = '1' then
    v_digits := substr(v_digits, 2);
  elsif left(v_digits, 2) = '44' and length(v_digits) > 10 then
    v_digits := substr(v_digits, 3);
  end if;

  v_digits := regexp_replace(v_digits, '^0+', '');

  if length(v_digits) < 7 then
    return null;
  end if;

  return v_digits;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."preview_child_grant"("p_token" "text") RETURNS TABLE("proposer_name" "text", "target_single_name_en" "text", "target_single_name_he" "text", "status" "text", "expires_at" timestamp with time zone, "access_level" "text")
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select a.name, s.first_name_en, s.first_name_he, cg.status, cg.expires_at, cg.access_level
  from public.child_grants cg
  join public.accounts a on a.id = cg.proposer_account_id
  join public.singles s on s.id = cg.target_single_id and s.account_id = cg.proposer_account_id
  where cg.token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
    and cg.status = 'pending'
    and cg.expires_at > now();
$$;

CREATE OR REPLACE FUNCTION "public"."preview_connection_invite"("p_token" "text") RETURNS TABLE("inviter_name" "text", "inviter_kind" "text", "status" "text", "expires_at" timestamp with time zone)
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select a.name, ci.inviter_kind, ci.status, ci.expires_at
  from public.connection_invites ci
  join public.accounts a on a.id = ci.inviter_account_id
  where ci.token_hash = encode(extensions.digest(p_token, 'sha256'), 'hex')
    and ci.status = 'pending'
    and ci.expires_at > now();
$$;

CREATE OR REPLACE FUNCTION "public"."preview_reference_merge"("p_loser_id" bigint, "p_winner_id" bigint) RETURNS "jsonb"
    LANGUAGE "plpgsql" STABLE
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_loser public."references";
  v_winner public."references";
begin
  v_account_id := public.current_context_id();

  select * into v_loser from public."references" r
  where r.id = p_loser_id and r.account_id = v_account_id;
  if not found then
    raise exception 'reference % not found in current account', p_loser_id;
  end if;

  select * into v_winner from public."references" r
  where r.id = p_winner_id and r.account_id = v_account_id;
  if not found then
    raise exception 'reference % not found in current account', p_winner_id;
  end if;

  return jsonb_build_object(
    'loser', to_jsonb(v_loser),
    'winner', to_jsonb(v_winner),
    'reference_links_count', (
      select count(*) from public.reference_links rl where rl.reference_id = p_loser_id
    ),
    'interactions_count', (
      select count(*) from public.interactions i
      where i.target_type = 'reference' and i.target_id = p_loser_id
    ),
    'open_tasks_count', (
      select count(*) from public.tasks t
      where t.target_type = 'reference' and t.target_id = p_loser_id and t.done_date is null
    ),
    'collisions', (
      select coalesce(jsonb_agg(
        jsonb_build_object(
          'shidduchim_id', l.shidduchim_id,
          'shidduch_name_en', s.name_en,
          'shidduch_name_he', s.name_he,
          'loser_link', jsonb_build_object(
            'id', l.id,
            'call_status', l.call_status,
            'what_they_said', l.what_they_said,
            'conversation_log_count', coalesce(jsonb_array_length(l.conversation_log), 0)
          ),
          'winner_link', jsonb_build_object(
            'id', w.id,
            'call_status', w.call_status,
            'what_they_said', w.what_they_said,
            'conversation_log_count', coalesce(jsonb_array_length(w.conversation_log), 0)
          )
        )
      ), '[]'::jsonb)
      from public.reference_links l
        join public.reference_links w
          on w.reference_id = p_winner_id
         and w.shidduchim_id = l.shidduchim_id
         and w.account_id = v_account_id
        left join public.shidduchim s on s.id = l.shidduchim_id
      where l.reference_id = p_loser_id
        and l.account_id = v_account_id
        and l.shidduchim_id is not null
    )
  );
end;
$$;

CREATE OR REPLACE FUNCTION "public"."purge_connection_dependents"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  delete from public.interactions
  where target_type = 'connection' and target_id = old.id;

  delete from public.tasks
  where target_type = 'connection' and target_id = old.id;

  delete from public.entity_files
  where target_type = 'connection' and target_id = old.id;

  return old;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."purge_polymorphic_dependents"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_target_type text := TG_ARGV[0];
begin
  delete from public.identity_signals
  where account_id = old.account_id and target_type = v_target_type and target_id = old.id;

  delete from public.interactions
  where account_id = old.account_id and target_type = v_target_type and target_id = old.id;

  delete from public.tasks
  where account_id = old.account_id and target_type = v_target_type and target_id = old.id;

  delete from public.entity_files
  where account_id = old.account_id and target_type = v_target_type and target_id = old.id;

  -- Story 7.1 (AC-10): a deleted shidduch takes its threads with it, on
  -- BOTH scope axes. thread_participants/messages cascade from this delete
  -- via their own composite FKs to threads (01_tables.sql) — no separate
  -- delete needed for them. An account_id = old.account_id predicate alone
  -- would miss a connection-scoped thread about the same subject (its
  -- account_id is NULL), leaving a shadchan holding a conversation about a
  -- deleted shidduch, pointing at a dangling subject — hence the exists()
  -- arm walking the connection back to old.account_id. v_target_type is
  -- 'reference'/'single'/'shadchan' for the other three callers of this
  -- function; none of those ever matches a thread's subject_type
  -- ('shidduch'/'relationship'), so this delete is a no-op for them.
  delete from public.threads t
  where t.subject_type = v_target_type
    and t.subject_id = old.id
    and (
      t.account_id = old.account_id
      or exists (
        select 1 from public.connections c
        where c.id = t.connection_id
          and c.household_account_id = old.account_id
      )
    );

  return old;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."record_cron_heartbeat"("p_worker" "text", "p_error" "text" DEFAULT NULL::"text", "p_failed_count" integer DEFAULT NULL::integer) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if p_error is not null and p_error not in ('rpc_failed', 'transport_failed', 'unknown') then
    raise exception 'invalid cron_heartbeat error code: %', p_error
      using errcode = 'invalid_parameter_value';
  end if;

  insert into public.cron_heartbeat (worker, last_run_at, last_ok_at, last_error, last_failed_count)
  values (
    p_worker, now(),
    case when p_error is null then now() else null end,
    p_error,
    case when p_error is null then coalesce(p_failed_count, 0) else 0 end
  )
  on conflict (worker) do update
    set last_run_at = now(),
        last_ok_at = case when p_error is null then now() else public.cron_heartbeat.last_ok_at end,
        last_error = p_error,
        last_failed_count = case
          when p_error is null then coalesce(p_failed_count, 0)
          else public.cron_heartbeat.last_failed_count
        end;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."redt_via_connection"("p_connection_id" bigint, "p_subject" "text", "p_raw_text" "text", "p_attachments" "jsonb" DEFAULT NULL::"jsonb") RETURNS "public"."inbox_items"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_connection public.connections;
  v_shadchan_name text;
  v_row public.inbox_items;
  v_thread public.threads;
  v_household_member_ids bigint[];
begin
  select * into v_connection from public.connections
    where id = p_connection_id and status = 'accepted';
  if v_connection is null then
    raise exception 'connection % is not an active connection', p_connection_id
      using errcode = 'insufficient_privilege';
  end if;

  if public.current_context_id() is distinct from v_connection.shadchanus_account_id then
    raise exception 'caller is not an active member of this connection''s shadchanus context'
      using errcode = 'insufficient_privilege';
  end if;

  -- Finding 5: p_raw_text becomes messages.body (NOT NULL) further down —
  -- reject it here, up front, with a message naming THIS rule rather than
  -- letting the caller hit that table's own constraint error later.
  if p_raw_text is null or length(trim(p_raw_text)) = 0 then
    raise exception 'redt text is required' using errcode = 'check_violation';
  end if;

  if length(p_raw_text) > 20000 then
    raise exception 'redt text is too long (% characters, limit 20000)', length(p_raw_text)
      using errcode = 'check_violation';
  end if;

  if p_subject is not null and length(p_subject) > 500 then
    raise exception 'redt subject is too long (% characters, limit 500)', length(p_subject)
      using errcode = 'check_violation';
  end if;

  -- Every legitimate writer (the Postmark inbound webhook, extractAndUpload
  -- Attachments.ts) always produces an array or null; a scalar or object
  -- here can only come from a direct RPC call bypassing every shipped UI
  -- (RedtComposeDialog.tsx never sends anything but null — see its own
  -- header comment). Size-capped for the same reason p_raw_text is: an
  -- unbounded client jsonb value would otherwise grow the household's row
  -- without limit.
  if p_attachments is not null and (
    jsonb_typeof(p_attachments) is distinct from 'array'
    or length(p_attachments::text) > 20000
  ) then
    raise exception 'redt attachments must be a JSON array no larger than 20000 characters'
      using errcode = 'check_violation';
  end if;

  select name into v_shadchan_name from public.accounts
    where id = v_connection.shadchanus_account_id;

  insert into public.inbox_items (
    account_id, source, subject, raw_text, sender, attachments, status, connection_id
  ) values (
    v_connection.household_account_id, 'shadchan', p_subject, p_raw_text,
    v_shadchan_name, p_attachments, 'unresolved', p_connection_id
  )
  returning * into v_row;

  -- Task 3 (AC-5): mirror this redt into a connection-scoped thread (Epic 7
  -- shape) so the shadchan retains their own durable record of what they
  -- sent — never the inbox_items row itself (household-scoped, unreachable
  -- to them per AD-20) and never the resulting shidduchim row's pipeline
  -- state. create_thread() is the ONE thread-creation function (7.1's,
  -- widened by 7.4 to accept p_connection_id) — never a second bespoke
  -- insert into public.threads. It already inserts the calling shadchan
  -- (via current_member_id()) as a participant, so p_participant_member_ids
  -- only needs the household's ACTIVE account_members ids.
  select array_agg(id) into v_household_member_ids
  from public.account_members
  where account_id = v_connection.household_account_id and status = 'active';

  -- Plain assignment, not `select ... into v_thread`: the latter raises a
  -- spurious "invalid input syntax for type bigint" against create_thread()'s
  -- own composite return value on this Postgres version when the call uses
  -- named-parameter (`:=`) syntax — reproduced in isolation against a
  -- minimal fixture; assignment form is unaffected and is what every other
  -- composite-returning call in this file already uses.
  v_thread := public.create_thread(
    p_subject_type := 'relationship',
    p_connection_id := p_connection_id,
    p_participant_member_ids := coalesce(v_household_member_ids, '{}')
  );

  -- There is no create_message()/send_message() RPC anywhere in the shipped
  -- schema: public.messages grants INSERT directly to authenticated, gated
  -- only by its own RLS ("Messages insertable by an existing participant",
  -- 05_policies.sql) — so this is necessarily a direct insert, the only
  -- path, mirroring the exact shape a client insert would use. Only
  -- thread_id/body are set: set_message_defaults() (04_triggers.sql-wired
  -- BEFORE INSERT) copies account_id/connection_id from the thread and
  -- stamps sender_member_id from current_member_id() itself — setting them
  -- again here would be a second place computing the same defaults
  -- (.claude/rules/coding-style.md DRY).
  insert into public.messages (thread_id, body)
  values (v_thread.id, p_raw_text);

  return v_row;
end;
$$;

-- SECURITY DEFINER (not the invoker's RLS): this trigger's UPDATE writes 4
-- denormalized columns derived entirely from redts (never client-supplied),
-- so it doesn't widen what any caller can directly do -- it only makes the
-- trigger's own bookkeeping work regardless of who fired it. Without this,
-- a caller who can write redts but lacks a corresponding UPDATE policy on
-- shidduchim (e.g. a future grant-scoped redts writer) causes this UPDATE to
-- silently match zero rows -- no error, just a stale summary. See
-- redt_summary_trigger_security.sql for the reproduction and regression
-- guard.
CREATE OR REPLACE FUNCTION "public"."refresh_shidduch_redt_summary"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_shidduch_id bigint;
  v_last_shadchan bigint;
  v_last_date date;
  v_first_shadchan bigint;
  v_first_date date;
begin
  v_shidduch_id := coalesce(new.shidduchim_id, old.shidduchim_id);

  select r.shadchan_id, r.redt_date into v_last_shadchan, v_last_date
  from public.redts r
  where r.shidduchim_id = v_shidduch_id
  order by r.redt_date desc, r.id desc
  limit 1;

  if not found then
    -- No redts remain (e.g. the last one was deleted); leave the summary as-is.
    return null;
  end if;

  select r.shadchan_id, r.redt_date into v_first_shadchan, v_first_date
  from public.redts r
  where r.shidduchim_id = v_shidduch_id
  order by r.redt_date asc, r.id asc
  limit 1;

  update public.shidduchim s
  set redt_date = v_last_date,
      shadchan_id = v_last_shadchan,
      first_suggested_by = v_first_shadchan,
      first_suggested_at = v_first_date
  where s.id = v_shidduch_id;

  return null;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."rehome_reference_interactions"("p_from_reference_id" bigint, "p_to_reference_id" bigint) RETURNS integer
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_moved integer;
begin
  v_account_id := public.current_context_id();
  if v_account_id is null then
    raise exception 'no account context';
  end if;

  if not exists (
    select 1 from public."references" r
    where r.id = p_from_reference_id and r.account_id = v_account_id
  ) or not exists (
    select 1 from public."references" r
    where r.id = p_to_reference_id and r.account_id = v_account_id
  ) then
    raise exception 'reference not found in current account';
  end if;

  update public.interactions i
  set target_id = p_to_reference_id
  where i.target_type = 'reference'
    and i.target_id = p_from_reference_id
    and i.account_id = v_account_id;

  get diagnostics v_moved = row_count;
  return v_moved;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."rehome_reference_link_interactions"("p_from_link_id" bigint, "p_to_link_id" bigint) RETURNS integer
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_moved integer;
begin
  v_account_id := public.current_context_id();
  if v_account_id is null then
    raise exception 'no account context';
  end if;

  -- Both links must belong to the caller AND concern the SAME shidduch. The
  -- second half matters: without it this function would hand back exactly the
  -- capability the column-level UPDATE revoke removed — moving a candid note
  -- onto a different shidduch, and so changing whose visibility it inherits.
  -- The only caller, merge_references, only ever re-homes between two links for
  -- the same shidduch, so nothing legitimate needs more than this.
  if not exists (
    select 1
    from public.reference_links l
      join public.reference_links w
        on w.id = p_to_link_id
       and w.account_id = v_account_id
       and w.shidduchim_id is not distinct from l.shidduchim_id
    where l.id = p_from_link_id
      and l.account_id = v_account_id
  ) then
    raise exception 'reference links not found in current account, or not for the same shidduch';
  end if;

  update public.interactions i
  set reference_link_id = p_to_link_id
  where i.reference_link_id = p_from_link_id
    and i.account_id = v_account_id;

  get diagnostics v_moved = row_count;
  return v_moved;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."release_ai_parse_attempt"("p_account_id" bigint, "p_attempt_id" bigint, "p_generation" bigint) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_period text;
  v_generation bigint;
  v_status text;
begin
  update public.ai_parse_attempts
     set status = 'failed', result = null
   where id = p_attempt_id
     and account_id = p_account_id
     and status = 'in_progress'
     and generation = p_generation
  returning period into v_period;

  if found then
    update public.ai_usage
       set resumes_parsed = greatest(resumes_parsed - 1, 0)
     where account_id = p_account_id
       and period = v_period;
    return jsonb_build_object('outcome', 'applied');
  end if;

  select generation, status
    into v_generation, v_status
  from public.ai_parse_attempts
  where id = p_attempt_id and account_id = p_account_id;

  if not found then
    raise exception 'ai_parse_attempts % is not releasable for account %', p_attempt_id, p_account_id;
  end if;

  if v_generation = p_generation and v_status = 'failed' then
    -- Idempotent retry of THIS SAME generation's own already-applied
    -- release.
    return jsonb_build_object('outcome', 'applied');
  end if;

  return jsonb_build_object('outcome', 'superseded');
end;
$$;

CREATE OR REPLACE FUNCTION "public"."claim_ai_reread_attempt"("p_account_id" bigint, "p_resume_id" bigint, "p_request_id" uuid, "p_current_schema_version" smallint, "p_file_identity" text DEFAULT NULL::text) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  c_lease constant interval := interval '5 minutes';
  v_period text := to_char(now(), 'YYYY-MM');
  v_attempt public.ai_reread_attempts;
  v_limit integer;
  v_new_count integer;
  v_reclaim_attempt_id bigint;
  v_shidduch_id bigint;
begin
  if p_account_id is null or p_resume_id is null or p_request_id is null then
    raise exception 're-read claim requires account, resume and request'
      using errcode = 'invalid_parameter_value';
  end if;

  -- Global storage-writer lock order is parent shidduch -> advisory fence ->
  -- child rows/queue. Keep reread claims in that order so a claim/delete pair
  -- cannot deadlock.
  select s.id into v_shidduch_id
  from public.shidduchim s
  join public.resumes r on r.shidduchim_id = s.id
  where r.id = p_resume_id and r.account_id = p_account_id
  for update of s;
  perform public.account_storage_lock(p_account_id);

  -- The service-role RPC is an independent trust boundary from the Worker.
  -- Reject a forged account/resume pair before retention, quota reservation,
  -- or any ledger write can occur.
  if not exists (
    select 1
    from public.resumes
    where id = p_resume_id and account_id = p_account_id
  ) then
    raise exception 're-read resume does not belong to account'
      using errcode = 'foreign_key_violation';
  end if;

  with doomed as (
    select id
    from public.ai_reread_attempts
    where status in ('completed', 'failed')
      and updated_at < now() - interval '30 days'
    order by updated_at
    limit 100
  )
  delete from public.ai_reread_attempts a
  using doomed
  where a.id = doomed.id;

  perform pg_advisory_xact_lock(
    hashtextextended(format('ai-reread-resume:%s', p_resume_id), 0)
  );

  select * into v_attempt
  from public.ai_reread_attempts
  where account_id = p_account_id
    and resume_id = p_resume_id
    and request_id = p_request_id
  for update;

  if found then
    if v_attempt.status = 'completed' then
      return jsonb_build_object(
        'outcome', 'replayed', 'attempt_id', v_attempt.id,
        'generation', v_attempt.generation
      );
    end if;

    if v_attempt.status = 'in_progress' then
      if v_attempt.lease_expires_at > now() then
        return jsonb_build_object(
          'outcome', 'in_progress', 'attempt_id', v_attempt.id,
          'generation', v_attempt.generation
        );
      end if;
      update public.ai_reread_attempts
      set generation = generation + 1,
          file_identity = coalesce(p_file_identity, file_identity),
          lease_expires_at = now() + c_lease, updated_at = now()
      where id = v_attempt.id
      returning * into v_attempt;
      return jsonb_build_object(
        'outcome', 'reserved', 'attempt_id', v_attempt.id,
        'generation', v_attempt.generation
      );
    end if;

    -- A failed request may be retried with the same idempotency key.  It
    -- keeps its ledger row, but must reserve one new unit before becoming
    -- the next generation; the update below avoids a unique-key insert.
    if v_attempt.status = 'failed' then
      v_reclaim_attempt_id := v_attempt.id;
    end if;
  end if;

  select * into v_attempt
  from public.ai_reread_attempts
  where resume_id = p_resume_id and status = 'in_progress'
  for update;
  if found then
    if v_attempt.account_id = p_account_id
       and v_attempt.lease_expires_at <= now() then
      update public.ai_reread_attempts
      set request_id = p_request_id, generation = generation + 1,
          file_identity = coalesce(p_file_identity, file_identity),
          lease_expires_at = now() + c_lease, updated_at = now()
      where id = v_attempt.id and account_id = p_account_id
      returning * into v_attempt;
      return jsonb_build_object(
        'outcome', 'reserved', 'attempt_id', v_attempt.id,
        'generation', v_attempt.generation
      );
    end if;
    return jsonb_build_object(
      'outcome', 'busy', 'attempt_id', v_attempt.id,
      'generation', v_attempt.generation
    );
  end if;

  v_limit := public.ai_resume_limit_for_account(p_account_id);
  if v_limit <= 0 then
    if exists (
      select 1 from public.subscription
      where account_id = p_account_id and plan = 'ai' and status = 'active'
    ) then
      return jsonb_build_object('outcome', 'no_allowance');
    end if;
    return jsonb_build_object('outcome', 'not_entitled');
  end if;

  insert into public.ai_usage as u (account_id, period, resumes_parsed)
  values (p_account_id, v_period, 1)
  on conflict (account_id, period) do update
    set resumes_parsed = u.resumes_parsed + 1
    where u.resumes_parsed < v_limit
  returning u.resumes_parsed into v_new_count;
  if not found then
    return jsonb_build_object('outcome', 'no_allowance');
  end if;

  if v_reclaim_attempt_id is not null then
    update public.ai_reread_attempts
    set period = v_period, status = 'in_progress', generation = generation + 1,
        file_identity = coalesce(p_file_identity, file_identity),
        lease_expires_at = now() + c_lease, updated_at = now()
    where id = v_reclaim_attempt_id and account_id = p_account_id
      and status = 'failed'
    returning * into v_attempt;
  else
    insert into public.ai_reread_attempts
      (account_id, resume_id, file_identity, request_id, period, status, generation,
       lease_expires_at, updated_at)
    values
      (p_account_id, p_resume_id, p_file_identity, p_request_id, v_period, 'in_progress', 1,
       now() + c_lease, now())
    returning * into v_attempt;
  end if;

  return jsonb_build_object(
    'outcome', 'reserved', 'attempt_id', v_attempt.id,
    'generation', v_attempt.generation
  );
end;
$$;

CREATE OR REPLACE FUNCTION "public"."apply_ai_reread_sections"("p_account_id" bigint, "p_resume_id" bigint, "p_attempt_id" bigint, "p_generation" bigint, "p_original_sections" jsonb, "p_next_sections" jsonb, "p_schema_version" smallint) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_attempt public.ai_reread_attempts;
  v_shidduch_id bigint;
begin
  if p_account_id is null or p_resume_id is null or p_attempt_id is null
     or p_generation is null or p_next_sections is null
     or p_schema_version is null then
    raise exception 're-read apply requires account, resume, attempt, generation, sections and schema version'
      using errcode = 'invalid_parameter_value';
  end if;

  -- Lock the shidduch parent before the ledger generation. Delete takes the
  -- parent FOR UPDATE first, so apply/delete share one lock order.
  select s.id into v_shidduch_id
  from public.shidduchim s
  join public.resumes r on r.shidduchim_id = s.id
  where r.id = p_resume_id and r.account_id = p_account_id
  for share of s;

  -- Lock the ledger generation before touching the resume. The sections CAS
  -- and this completion update are one transaction, so an exception after
  -- the row update rolls both changes back and release_ai_reread_attempt()
  -- can safely refund the reservation.
  select * into v_attempt
  from public.ai_reread_attempts
  where id = p_attempt_id
    and account_id = p_account_id
    and resume_id = p_resume_id
  for update;
  if not found then
    raise exception 'ai_reread_attempts % is not applicable to account % and resume %',
      p_attempt_id, p_account_id, p_resume_id;
  end if;

  if v_attempt.generation <> p_generation
     or v_attempt.status <> 'in_progress' then
    if v_attempt.generation = p_generation and v_attempt.status = 'completed' then
      return jsonb_build_object('outcome', 'applied');
    end if;
    return jsonb_build_object('outcome', 'superseded');
  end if;

  if not exists (
    select 1 from public.resumes
    where id = p_resume_id and account_id = p_account_id
  ) then
    raise exception 're-read resume does not belong to account'
      using errcode = 'foreign_key_violation';
  end if;

  update public.resumes
  set sections = p_next_sections
  where id = p_resume_id
    and account_id = p_account_id
    and sections is not distinct from p_original_sections;
  if not found then
    return jsonb_build_object('outcome', 'cas_failed');
  end if;

  update public.ai_reread_attempts
  set status = 'completed', result_schema_version = p_schema_version,
      lease_expires_at = now(), updated_at = now()
  where id = p_attempt_id and account_id = p_account_id
    and resume_id = p_resume_id
    and status = 'in_progress' and generation = p_generation;
  if not found then
    -- The locked row should make this unreachable. Keep it fail-closed so a
    -- future change cannot persist sections without consuming the unit.
    raise exception 're-read completion fence changed';
  end if;

  return jsonb_build_object('outcome', 'applied');
end;
$$;

CREATE OR REPLACE FUNCTION "public"."apply_ai_resume_read"("p_account_id" bigint, "p_resume_id" bigint, "p_attempt_id" bigint, "p_generation" bigint, "p_file_identity" text, "p_fields" jsonb, "p_extracted" jsonb, "p_sections" jsonb, "p_schema_version" smallint) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_attempt public.ai_reread_attempts;
  v_resume public.resumes;
  v_shidduch_id bigint;
  v_sections jsonb;
  v_extracted jsonb;
  v_selected_uploaded_at timestamptz;
  v_latest_uploaded_at timestamptz;
  v_selected_position bigint;
  v_latest_position bigint;
begin
  if p_account_id is null or p_resume_id is null or p_attempt_id is null
     or p_generation is null or p_file_identity is null
     or btrim(p_file_identity) = '' or p_fields is null
     or jsonb_typeof(p_fields) <> 'object' or p_sections is null
     or jsonb_typeof(p_sections) <> 'object' or p_schema_version is null then
    raise exception 'resume read apply requires account, resume, attempt, generation, file, fields, sections and schema version'
      using errcode = 'invalid_parameter_value';
  end if;

  -- Lock order is parent shidduch FOR SHARE -> attempt -> resume.
  select s.id into v_shidduch_id
  from public.shidduchim s
  join public.resumes r on r.shidduchim_id = s.id
  where r.id = p_resume_id and r.account_id = p_account_id
  for share of s;

  select * into v_attempt
  from public.ai_reread_attempts
  where id = p_attempt_id
    and account_id = p_account_id
    and resume_id = p_resume_id
  for update;
  if not found then
    raise exception 'ai_reread_attempts % is not applicable to account % and resume %',
      p_attempt_id, p_account_id, p_resume_id;
  end if;

  if v_attempt.generation <> p_generation
     or v_attempt.status <> 'in_progress' then
    if v_attempt.generation = p_generation and v_attempt.status = 'completed' then
      return jsonb_build_object('outcome', 'applied');
    end if;
    return jsonb_build_object('outcome', 'superseded');
  end if;

  select * into v_resume
  from public.resumes
  where id = p_resume_id and account_id = p_account_id
  for update;
  if not found then
    raise exception 'resume % does not belong to account %', p_resume_id, p_account_id
      using errcode = 'foreign_key_violation';
  end if;

  -- The caller names the uploaded version it displayed. A later upload must
  -- not let this inference write into whichever file happens to be newest by
  -- the time the model returns. Array position breaks ties, so an append with
  -- the same timestamp is still detected as a newer version.
  select (entry.value ->> 'uploaded_at')::timestamptz, entry.ordinality
    into v_selected_uploaded_at, v_selected_position
  from jsonb_array_elements(
    case when jsonb_typeof(v_resume.files) = 'array'
      then v_resume.files else '[]'::jsonb end
  ) with ordinality as entry(value, ordinality)
  where entry.value ->> 'path' = p_file_identity
  limit 1;

  select (entry.value ->> 'uploaded_at')::timestamptz, entry.ordinality
    into v_latest_uploaded_at, v_latest_position
  from jsonb_array_elements(
    case when jsonb_typeof(v_resume.files) = 'array'
      then v_resume.files else '[]'::jsonb end
  ) with ordinality as entry(value, ordinality)
  order by (entry.value ->> 'uploaded_at')::timestamptz desc, entry.ordinality desc
  limit 1;

  if v_selected_uploaded_at is null
     or v_latest_uploaded_at is null
     or v_selected_position <> v_latest_position then
    return jsonb_build_object('outcome', 'stale_file');
  end if;

  v_sections := case
    when jsonb_typeof(v_resume.sections) = 'object' then v_resume.sections
    else '{}'::jsonb
  end;
  v_sections := v_sections || jsonb_build_object(
    'learningHistory', case
      when jsonb_typeof(v_sections -> 'learningHistory') = 'array'
           and jsonb_array_length(v_sections -> 'learningHistory') > 0
        then v_sections -> 'learningHistory'
      when jsonb_typeof(v_sections -> 'learningHistory') not in ('array', 'null')
        then v_sections -> 'learningHistory'
      when jsonb_typeof(p_sections -> 'learningHistory') = 'array'
        then p_sections -> 'learningHistory'
      else '[]'::jsonb
    end,
    'references', case
      when jsonb_typeof(v_sections -> 'references') = 'array'
           and jsonb_array_length(v_sections -> 'references') > 0
        then v_sections -> 'references'
      when jsonb_typeof(v_sections -> 'references') not in ('array', 'null')
        then v_sections -> 'references'
      when jsonb_typeof(p_sections -> 'references') = 'array'
        then p_sections -> 'references'
      else '[]'::jsonb
    end,
    'additionalSections', case
      when jsonb_typeof(v_sections -> 'additionalSections') = 'array'
           and jsonb_array_length(v_sections -> 'additionalSections') > 0
        then v_sections -> 'additionalSections'
      when jsonb_typeof(v_sections -> 'additionalSections') not in ('array', 'null')
        then v_sections -> 'additionalSections'
      when jsonb_typeof(p_sections -> 'additionalSections') = 'array'
        then p_sections -> 'additionalSections'
      else '[]'::jsonb
    end,
    'schemaVersion', p_schema_version
  );

  v_extracted := case
    when v_resume.extracted is null
         or jsonb_typeof(v_resume.extracted) = 'null'
         or v_resume.extracted = '{}'::jsonb
      then coalesce(p_extracted, '{}'::jsonb)
    else v_resume.extracted
  end;

  if v_resume.shidduchim_id is not null then
    update public.shidduchim
    set name_en = case when (name_en is null or btrim(name_en) = '')
        and jsonb_typeof(p_fields -> 'name_en') = 'string'
      then nullif(btrim(p_fields ->> 'name_en'), '') else name_en end,
      name_he = case when (name_he is null or btrim(name_he) = '')
        and jsonb_typeof(p_fields -> 'name_he') = 'string'
      then nullif(btrim(p_fields ->> 'name_he'), '') else name_he end,
      father_en = case when (father_en is null or btrim(father_en) = '')
        and jsonb_typeof(p_fields -> 'father_en') = 'string'
      then nullif(btrim(p_fields ->> 'father_en'), '') else father_en end,
      father_he = case when (father_he is null or btrim(father_he) = '')
        and jsonb_typeof(p_fields -> 'father_he') = 'string'
      then nullif(btrim(p_fields ->> 'father_he'), '') else father_he end,
      mother_en = case when (mother_en is null or btrim(mother_en) = '')
        and jsonb_typeof(p_fields -> 'mother_en') = 'string'
      then nullif(btrim(p_fields ->> 'mother_en'), '') else mother_en end,
      mother_he = case when (mother_he is null or btrim(mother_he) = '')
        and jsonb_typeof(p_fields -> 'mother_he') = 'string'
      then nullif(btrim(p_fields ->> 'mother_he'), '') else mother_he end,
      seminary_en = case when (seminary_en is null or btrim(seminary_en) = '')
        and jsonb_typeof(p_fields -> 'seminary_en') = 'string'
      then nullif(btrim(p_fields ->> 'seminary_en'), '') else seminary_en end,
      seminary_he = case when (seminary_he is null or btrim(seminary_he) = '')
        and jsonb_typeof(p_fields -> 'seminary_he') = 'string'
      then nullif(btrim(p_fields ->> 'seminary_he'), '') else seminary_he end,
      shul_en = case when (shul_en is null or btrim(shul_en) = '')
        and jsonb_typeof(p_fields -> 'shul_en') = 'string'
      then nullif(btrim(p_fields ->> 'shul_en'), '') else shul_en end,
      shul_he = case when (shul_he is null or btrim(shul_he) = '')
        and jsonb_typeof(p_fields -> 'shul_he') = 'string'
      then nullif(btrim(p_fields ->> 'shul_he'), '') else shul_he end,
      location_en = case when (location_en is null or btrim(location_en) = '')
        and jsonb_typeof(p_fields -> 'location_en') = 'string'
      then nullif(btrim(p_fields ->> 'location_en'), '') else location_en end,
      location_he = case when (location_he is null or btrim(location_he) = '')
        and jsonb_typeof(p_fields -> 'location_he') = 'string'
      then nullif(btrim(p_fields ->> 'location_he'), '') else location_he end,
      age = case when age is null
        and jsonb_typeof(p_fields -> 'age') = 'number'
        and p_fields ->> 'age' ~ '^-?[0-9]+$'
      then (p_fields ->> 'age')::integer else age end,
      height = case when (height is null or btrim(height) = '')
        and jsonb_typeof(p_fields -> 'height') = 'string'
      then nullif(btrim(p_fields ->> 'height'), '') else height end,
      person_gender = case when (person_gender is null or btrim(person_gender) = '')
        and jsonb_typeof(p_fields -> 'person_gender') = 'string'
      then nullif(btrim(p_fields ->> 'person_gender'), '') else person_gender end,
      kohen_status = case when (kohen_status is null or btrim(kohen_status) = '')
        and jsonb_typeof(p_fields -> 'kohen_status') = 'string'
      then nullif(btrim(p_fields ->> 'kohen_status'), '') else kohen_status end,
      marital_status = case when (marital_status is null or btrim(marital_status) = '')
        and jsonb_typeof(p_fields -> 'marital_status') = 'string'
      then nullif(btrim(p_fields ->> 'marital_status'), '') else marital_status end
    where id = v_resume.shidduchim_id and account_id = p_account_id;
    if not found then
      raise exception 'resume % has no owned shidduch %', p_resume_id, v_resume.shidduchim_id
        using errcode = 'foreign_key_violation';
    end if;
  end if;

  update public.resumes
  set extracted = v_extracted,
      sections = v_sections
  where id = p_resume_id and account_id = p_account_id;
  if not found then
    raise exception 'resume % disappeared during apply', p_resume_id;
  end if;

  update public.ai_reread_attempts
  set status = 'completed', result_schema_version = p_schema_version,
      lease_expires_at = now(), updated_at = now()
  where id = p_attempt_id and account_id = p_account_id
    and resume_id = p_resume_id and status = 'in_progress'
    and generation = p_generation;
  if not found then
    raise exception 'resume read completion fence changed';
  end if;

  return jsonb_build_object('outcome', 'applied');
end;
$$;

CREATE OR REPLACE FUNCTION "public"."release_ai_reread_attempt"("p_account_id" bigint, "p_attempt_id" bigint, "p_generation" bigint) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_period text;
  v_generation bigint;
  v_status text;
begin
  update public.ai_reread_attempts
  set status = 'failed', lease_expires_at = now(), updated_at = now()
  where id = p_attempt_id and account_id = p_account_id
    and status = 'in_progress' and generation = p_generation
  returning period into v_period;
  if found then
    update public.ai_usage
    set resumes_parsed = greatest(resumes_parsed - 1, 0)
    where account_id = p_account_id and period = v_period;
    return jsonb_build_object('outcome', 'applied');
  end if;

  select generation, status into v_generation, v_status
  from public.ai_reread_attempts
  where id = p_attempt_id and account_id = p_account_id;
  if not found then
    raise exception 'ai_reread_attempts % is not releasable for account %',
      p_attempt_id, p_account_id;
  end if;
  if v_generation = p_generation and v_status = 'failed' then
    return jsonb_build_object('outcome', 'applied');
  end if;
  return jsonb_build_object('outcome', 'superseded');
end;
$$;

CREATE OR REPLACE FUNCTION "public"."remove_persona"("p_persona" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_user_id uuid := auth.uid();
  v_membership_id bigint;
  v_account_id bigint;
  v_role text;
  v_single_id bigint;
  v_persona_count int;
  v_holds_single boolean;
  v_other_singles_count int;
  v_other_admins_count int;
  v_archived_account_id bigint;
  v_was_active boolean;
  v_new_active_account_id bigint;
begin
  if v_user_id is null then
    raise exception 'remove_persona requires an authenticated caller'
      using errcode = 'insufficient_privilege';
  end if;

  if p_persona not in ('single', 'parent', 'shadchan') then
    raise exception 'unknown persona: %', p_persona
      using errcode = 'invalid_parameter_value';
  end if;

  if exists (
    select 1
    from public.account_members am
    join public.demo_run_accounts dra on dra.account_id = am.account_id
    join public.demo_runs dr on dr.id = dra.run_id
    where am.user_id = v_user_id
      and am.status = 'active'
      and dr.status in ('seeding', 'active', 'clearing', 'failed')
  ) then
    raise exception 'persona changes are unavailable while the official demo is active'
      using errcode = 'lock_not_available';
  end if;

  -- shadchan: archive the caller's shadchan-role membership outright. No-op
  -- if none is active (mirrors add_persona()'s idempotent-no-op idiom).
  if p_persona = 'shadchan' then
    select id, account_id into v_membership_id, v_account_id
    from public.account_members
    where user_id = v_user_id and status = 'active' and role = 'shadchan'
    order by id
    limit 1;

    if v_membership_id is not null then
      -- Review finding #1: refuse if this is the account's last active
      -- member and it still holds domain data (see guard_persona_removal()).
      perform public.guard_persona_removal(v_membership_id, v_account_id);
      update public.account_members set status = 'archived' where id = v_membership_id;
      v_archived_account_id := v_account_id;
    end if;
  end if;

  -- single: archive the caller's own singles row, but only if it hangs off
  -- an OWNING membership (parent_admin/self_manager — an invited single-role
  -- member's record is managed by the household's parent_admin, never by
  -- this function) and the caller holds at least one other active persona.
  -- No-op if the caller holds no active single persona at all.
  if p_persona = 'single' then
    -- Review finding #3: owning-role candidates (self-managed) must always
    -- be picked over a non-owning invited-single candidate, or a caller who
    -- both self-manages their own single AND is invited as a `single`
    -- elsewhere would be told "ask your household admin" for the record
    -- they DO own, whenever `order by s.id` happened to surface the
    -- non-owning row first. Ordering owning-role first means the
    -- "ask your household admin" branch below is only ever reached when no
    -- owning candidate exists at all.
    select s.id, am.role into v_single_id, v_role
    from public.singles s
    join public.account_members am on am.id = s.member_id
    where am.user_id = v_user_id
      and am.status = 'active'
      and s.status = 'active'
      and (am.role = 'single' or public.is_owning_membership_role(am.role))
    order by public.is_owning_membership_role(am.role) desc, s.id
    limit 1;

    if v_single_id is not null then
      if not public.is_owning_membership_role(v_role) then
        raise exception 'ask your household admin'
          using errcode = 'insufficient_privilege';
      end if;

      -- "at least one other active persona": my_personas() already reports
      -- this exact single persona, so a total count of 1 means it is the
      -- caller's only one.
      select count(*) into v_persona_count from public.my_personas();
      if v_persona_count <= 1 then
        raise exception 'cannot remove your only persona'
          using errcode = 'check_violation';
      end if;

      update public.singles set status = 'archived' where id = v_single_id;
    end if;
  end if;

  -- parent: refuse when the household has other active singles and no other
  -- active parent_admin would remain to manage them; otherwise demote to
  -- self_manager (role only, never account_id — enforce_household_scope()
  -- only fires on account_id changes) if the caller still holds the single
  -- persona in this same household, else archive the membership outright.
  if p_persona = 'parent' then
    select id, account_id into v_membership_id, v_account_id
    from public.account_members
    where user_id = v_user_id and status = 'active' and role = 'parent_admin'
    order by id
    limit 1;

    if v_membership_id is not null then
      select exists (
        select 1 from public.singles
        where member_id = v_membership_id and status = 'active'
      ) into v_holds_single;

      select count(*) into v_other_singles_count
      from public.singles
      where account_id = v_account_id
        and status = 'active'
        and member_id is distinct from v_membership_id;

      select count(*) into v_other_admins_count
      from public.account_members
      where account_id = v_account_id
        and status = 'active'
        and role = 'parent_admin'
        and id <> v_membership_id;

      if v_other_singles_count > 0 and v_other_admins_count = 0 then
        raise exception 'cannot remove parent — no other admin manages this household''s other singles'
          using errcode = 'check_violation';
      end if;

      if v_holds_single then
        update public.account_members set role = 'self_manager' where id = v_membership_id;
      else
        -- Review finding #1: refuse if this is the account's last active
        -- member and it still holds domain data (see guard_persona_removal()).
        -- Covers the case the dependents check above cannot: a household
        -- with only paused singles, or only references/shadchanim/tasks and
        -- no singles at all, still gets orphaned by an outright archive.
        perform public.guard_persona_removal(v_membership_id, v_account_id);
        update public.account_members set status = 'archived' where id = v_membership_id;
        v_archived_account_id := v_account_id;
      end if;
    end if;
  end if;

  -- AC-7: if a membership was just archived above and it was the caller's
  -- active context, re-activate any other remaining active membership, or
  -- clear to NULL if none remain (the fail-closed representation AD-19
  -- specifies). Always activate_context_for() — 2.1's single private
  -- writer — never a second writer of member_state, and never
  -- set_active_context() (it raises rather than writing NULL and would
  -- re-validate a membership this function has just proven).
  if v_archived_account_id is not null then
    select (ms.active_account_id = v_archived_account_id) into v_was_active
    from public.member_state ms
    where ms.user_id = v_user_id;

    if coalesce(v_was_active, false) then
      select am.account_id into v_new_active_account_id
      from public.account_members am
      where am.user_id = v_user_id and am.status = 'active'
      order by am.id
      limit 1;

      perform public.activate_context_for(v_user_id, v_new_active_account_id);
    end if;

    -- guard_persona_removal() above has already proven this account is either
    -- still held by someone else or disposable, so an account left with no
    -- active member here is empty by construction and must not survive: it
    -- would be unreachable forever. Deliberately AFTER the context handoff,
    -- so the caller is moved somewhere valid before their old account goes.
    if not exists (
      select 1 from public.account_members
      where account_id = v_archived_account_id and status = 'active'
    ) then
      perform public.dispose_orphaned_account(v_archived_account_id);
    end if;
  end if;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."remove_persona_admin"("p_target_account_member_id" bigint, "p_target_type" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_user_id uuid := auth.uid();
  v_account_id bigint;
  v_caller_role text;
  v_caller_membership_id bigint;
  v_target_membership public.account_members;
  v_target_single_id bigint;
  v_target_single_member_id bigint;
  v_holds_single boolean;
  v_other_singles_count int;
  v_other_admins_count int;
  v_archived_account_id bigint;
  v_was_active boolean;
  v_new_active_account_id bigint;
begin
  if v_user_id is null then
    raise exception 'remove_persona_admin requires an authenticated caller'
      using errcode = 'insufficient_privilege';
  end if;

  if p_target_type not in ('member', 'single') then
    raise exception 'unknown target_type: %', p_target_type
      using errcode = 'invalid_parameter_value';
  end if;

  v_account_id := public.current_context_id();
  if v_account_id is null then
    raise exception 'no active context'
      using errcode = 'insufficient_privilege';
  end if;

  -- Caller must be parent_admin in this account
  select am.id, am.role into v_caller_membership_id, v_caller_role
  from public.account_members am
  where am.account_id = v_account_id
    and am.user_id = v_user_id
    and am.status = 'active'
  order by am.id
  limit 1;

  if v_caller_membership_id is null or v_caller_role <> 'parent_admin' then
    raise exception 'only a parent_admin may remove another person'
      using errcode = 'insufficient_privilege';
  end if;

  -- Target must be in the same account
  select * into v_target_membership
  from public.account_members
  where id = p_target_account_member_id
    and account_id = v_account_id;

  if not found then
    raise exception 'target membership % not found in this household', p_target_account_member_id
      using errcode = 'check_violation';
  end if;

  -- Cannot remove yourself via this path (use remove_persona() instead)
  if v_target_membership.user_id = v_user_id then
    raise exception 'use remove_persona() to remove your own persona'
      using errcode = 'check_violation';
  end if;

  -- member branch: archive the target's account_members row
  if p_target_type = 'member' then
    if v_target_membership.status = 'active' then
      -- Refuse if this would orphan the account (reuse guard_persona_removal)
      perform public.guard_persona_removal(v_target_membership.id, v_account_id);
      update public.account_members set status = 'archived' where id = v_target_membership.id;
      v_archived_account_id := v_account_id;
      -- Same reasoning as remove_persona(): the guard has proven the account
      -- is disposable if this was its last live member, and an account with
      -- none is unreachable forever. dispose_orphaned_account() clears the
      -- target's own member_state pointer on the way out.
      if not exists (
        select 1 from public.account_members
        where account_id = v_account_id and status = 'active'
      ) then
        perform public.dispose_orphaned_account(v_account_id);
      end if;
    end if;
  end if;

  -- single branch: archive the target's singles row (if they have one linked to this membership)
  if p_target_type = 'single' then
    select s.id, s.member_id into v_target_single_id, v_target_single_member_id
    from public.singles s
    where s.member_id = v_target_membership.id
      and s.account_id = v_account_id
      and s.status = 'active'
    order by s.id
    limit 1;

    if v_target_single_id is not null then
      -- If the target membership holds a single, check the parent guard
      -- (cannot remove parent_admin if other active singles exist and no other admin)
      select exists (
        select 1 from public.singles
        where member_id = v_target_membership.id and status = 'active'
      ) into v_holds_single;

      select count(*) into v_other_singles_count
      from public.singles
      where account_id = v_account_id
        and status = 'active'
        and member_id is distinct from v_target_membership.id;

      select count(*) into v_other_admins_count
      from public.account_members
      where account_id = v_account_id
        and status = 'active'
        and role = 'parent_admin'
        and id <> v_caller_membership_id;

      if v_other_singles_count > 0 and v_other_admins_count = 0 then
        raise exception 'cannot remove single — no other admin manages this household''s other singles'
          using errcode = 'check_violation';
      end if;

      update public.singles set status = 'archived' where id = v_target_single_id;
    end if;
  end if;

  -- AC-7: if a membership was just archived and it was the target's active
  -- context, we do NOT switch the target's context here — the target's own
  -- member_state is theirs to manage. We only handle the CALLER's context
  -- handoff if the caller archived their own membership (which this function
  -- prevents above). The target's context will naturally fail closed on their
  -- next request (current_context_id() requires status='active').
end;
$$;

CREATE OR REPLACE FUNCTION "public"."restore_persona_admin"("p_target_account_member_id" bigint, "p_target_type" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_user_id uuid := auth.uid();
  v_account_id bigint;
  v_caller_role text;
  v_caller_membership_id bigint;
  v_target_membership public.account_members;
  v_target_single_id bigint;
begin
  if v_user_id is null then
    raise exception 'restore_persona_admin requires an authenticated caller'
      using errcode = 'insufficient_privilege';
  end if;

  if p_target_type not in ('member', 'single') then
    raise exception 'unknown target_type: %', p_target_type
      using errcode = 'invalid_parameter_value';
  end if;

  v_account_id := public.current_context_id();
  if v_account_id is null then
    raise exception 'no active context'
      using errcode = 'insufficient_privilege';
  end if;

  -- Caller must be parent_admin in this account
  select am.id, am.role into v_caller_membership_id, v_caller_role
  from public.account_members am
  where am.account_id = v_account_id
    and am.user_id = v_user_id
    and am.status = 'active'
  order by am.id
  limit 1;

  if v_caller_membership_id is null or v_caller_role <> 'parent_admin' then
    raise exception 'only a parent_admin may restore a person'
      using errcode = 'insufficient_privilege';
  end if;

  -- Target must be in the same account
  select * into v_target_membership
  from public.account_members
  where id = p_target_account_member_id
    and account_id = v_account_id;

  if not found then
    raise exception 'target membership % not found in this household', p_target_account_member_id
      using errcode = 'check_violation';
  end if;

  -- member branch: restore the target's account_members row
  if p_target_type = 'member' then
    if v_target_membership.status = 'archived' then
      update public.account_members set status = 'active' where id = v_target_membership.id;
      -- Also restore any singles row linked to this membership
      update public.singles
      set status = 'active'
      where member_id = v_target_membership.id
        and account_id = v_account_id
        and status = 'archived';
    end if;
  end if;

  -- single branch: restore the target's singles row
  if p_target_type = 'single' then
    select s.id into v_target_single_id
    from public.singles s
    where s.member_id = v_target_membership.id
      and s.account_id = v_account_id
      and s.status = 'archived'
    order by s.id
    limit 1;

    if v_target_single_id is not null then
      update public.singles set status = 'active' where id = v_target_single_id;
    end if;
  end if;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."revoke_child_grant"("p_grant_id" bigint) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_grant public.child_grants;
  v_actor_account_id bigint := public.current_context_id();
  v_target_account_id bigint;
  v_lock_account_id bigint;
  v_lock_accounts bigint[];
begin
  select * into v_grant from public.child_grants where id = p_grant_id;

  if not found
     or v_actor_account_id is null
     or v_actor_account_id <> v_grant.proposer_account_id
     or not exists (
    select 1 from public.account_members am
    where am.account_id = v_actor_account_id
      and am.user_id = auth.uid()
      and am.status = 'active'
      and am.role in ('parent_admin', 'self_manager')
  ) then
    raise exception 'child grant % not found', p_grant_id;
  end if;

  select account_id into v_target_account_id
  from public.singles
  where id = v_grant.target_single_id
  for share;
  v_lock_accounts := array[
    v_grant.proposer_account_id,
    v_grant.grantee_account_id,
    v_grant.severed_by_account_id,
    v_target_account_id,
    v_actor_account_id
  ];
  for v_lock_account_id in
    select distinct account_id
    from unnest(v_lock_accounts) requested(account_id)
    where account_id is not null
    order by account_id
  loop
    perform public.account_storage_lock(v_lock_account_id);
  end loop;
  perform public.demo_lock_account_axes(v_lock_accounts, 'update');

  select * into v_grant from public.child_grants where id = p_grant_id for update;
  if not found
     or v_actor_account_id is null
     or v_actor_account_id <> v_grant.proposer_account_id
     or not exists (
    select 1 from public.account_members am
    where am.account_id = v_actor_account_id
      and am.user_id = auth.uid()
      and am.status = 'active'
      and am.role in ('parent_admin', 'self_manager')
  ) then
    raise exception 'child grant % not found', p_grant_id;
  end if;

  if v_grant.status <> 'pending' then
    raise exception 'child grant % is not pending (status %)', p_grant_id, v_grant.status
      using errcode = 'check_violation';
  end if;

  update public.child_grants
  set status = 'revoked', revoked_at = now()
  where id = p_grant_id;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."revoke_connection_invite"("p_invite_id" bigint) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_invite public.connection_invites;
  v_actor_account_id bigint := public.current_context_id();
begin
  select * into v_invite from public.connection_invites where id = p_invite_id;

  if not found
     or v_actor_account_id is null
     or v_actor_account_id <> v_invite.inviter_account_id
     or not exists (
    select 1 from public.account_members am
    where am.account_id = v_actor_account_id and am.user_id = auth.uid() and am.status = 'active'
  ) then
    raise exception 'connection invite % not found', p_invite_id;
  end if;

  if v_invite.status <> 'pending' then
    raise exception 'connection invite % is not pending (status %)', p_invite_id, v_invite.status
      using errcode = 'check_violation';
  end if;

  update public.connection_invites
  set status = 'revoked', revoked_at = now()
  where id = p_invite_id;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."revoke_invite"("p_invite_id" bigint) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_caller_role text;
  v_invite public.invites;
begin
  v_account_id := public.current_context_id();

  select i.* into v_invite
  from public.invites i
  where i.id = p_invite_id and i.account_id = v_account_id;

  if not found then
    raise exception 'invite % not found in current context', p_invite_id;
  end if;

  select am.role into v_caller_role
  from public.account_members am
  where am.account_id = v_account_id
    and am.user_id = auth.uid()
    and am.status = 'active';

  if v_caller_role is null or not public.is_invite_capable_role(v_caller_role) then
    raise exception 'role % may not revoke invites', v_caller_role
      using errcode = 'insufficient_privilege';
  end if;

  -- The mirror of accept_invite()'s own pre-UPDATE guard, and the reason it
  -- has to exist HERE too: `invites_role_target_check` (01_tables.sql) is
  -- deliberately `not valid` forever, and `not valid` only exempts rows that
  -- already existed — every subsequent INSERT *and UPDATE* is still checked.
  -- A `role = 'single'` invite that predates Story 6.1's `target_single_id`
  -- column (Epic 2 shipped `single` as an ordinary invitable household role
  -- two epics earlier) therefore makes the UPDATE below raise a bare 23514
  -- the moment an admin clicks Revoke on it — a raw constraint violation
  -- surfaced to the client, not this function's vocabulary. accept_invite()
  -- was given this guard in the same story; revoke_invite() was not, and it
  -- reproduces on any production-shaped database that carries such a row.
  --
  -- It refuses rather than repairs, on purpose. Repairing would mean writing
  -- a `target_single_id` this invite never had (there is no honest value) or
  -- rewriting its `role`, and deleting it would erase a row the audit trail
  -- keeps for every other outcome. The row is already inert — accept_invite()
  -- refuses it with the same finality — so the honest answer is a refusal in
  -- this function's own words, naming the state.
  if v_invite.role = 'single' and v_invite.target_single_id is null then
    raise exception 'invite % predates single-invite targeting and cannot be revoked; it can never be accepted either', p_invite_id
      using errcode = 'check_violation';
  end if;

  -- Review finding #4 (2.8): the status check and the write used to be two
  -- separate statements (a plain SELECT already read above, then an
  -- unconditional UPDATE), leaving a window under READ COMMITTED where a
  -- concurrent accept_invite() could bind a membership from the SAME invite
  -- between this function's read and its write — both could commit, leaving
  -- an active member the admin believes they just cancelled. Re-checking
  -- `status = 'pending'` IN the UPDATE's WHERE clause closes it: Postgres
  -- re-evaluates that predicate against the latest committed row once any
  -- lock a concurrent writer held is released (EvalPlanQual), so whichever
  -- of revoke_invite()/accept_invite() commits first wins the row and the
  -- other sees it already transitioned and raises here instead of
  -- clobbering it.
  update public.invites
  set status = 'revoked'
  where id = p_invite_id and status = 'pending';

  if not found then
    raise exception 'invite % is not pending', p_invite_id
      using errcode = 'check_violation';
  end if;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."role_authority"("p_role" "text") RETURNS integer
    LANGUAGE "sql" IMMUTABLE
    SET "search_path" TO ''
    AS $$
  select case p_role
    when 'parent_admin' then 3
    when 'self_manager' then 2
    when 'helper' then 1
    when 'single' then 1
    when 'shadchan' then 1
    else 0
  end;
$$;

CREATE OR REPLACE FUNCTION "public"."set_account_id_default"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  if new.account_id is null then
    new.account_id := public.current_context_id();
  end if;
  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."set_account_inbound_email_token_default"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  if new.kind = 'household' then
    new.inbound_email_token := encode(extensions.gen_random_bytes(6), 'hex');
  end if;
  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."set_active_context"("p_account_id" bigint) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if not exists (
    select 1
    from public.account_members
    where user_id = auth.uid()
      and account_id = p_account_id
      and status = 'active'
  ) then
    raise exception 'no active membership of account %', p_account_id;
  end if;

  perform public.activate_context_for(auth.uid(), p_account_id);
end;
$$;

CREATE OR REPLACE FUNCTION "public"."set_entity_files_uploaded_by"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  new.uploaded_by_member_id := public.current_member_id();
  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."set_interaction_actor_member_id"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  new.actor_member_id := public.current_member_id();
  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."set_member_id_default"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO 'public'
    AS $$
BEGIN
  IF NEW.member_id IS NULL THEN
    SELECT id INTO NEW.member_id FROM members WHERE user_id = auth.uid();
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION "public"."set_message_defaults"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_connection_id bigint;
begin
  if new.account_id is null and new.connection_id is null then
    select t.account_id, t.connection_id into v_account_id, v_connection_id
    from public.threads t where t.id = new.thread_id;
    new.account_id := v_account_id;
    new.connection_id := v_connection_id;
  end if;
  if new.connection_id is not null then
    perform public.demo_assert_same_active_run(
      array[
        (select household_account_id from public.connections where id = new.connection_id),
        (select shadchanus_account_id from public.connections where id = new.connection_id)
      ],
      'message'
    );
  end if;
  new.sender_member_id := public.current_member_id();
  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."set_reference_norms"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  new.name_norm_en := public.normalize_identity_text(new.name_en);
  new.name_norm_he := public.normalize_identity_text(new.name_he);
  new.phone_norm := public.normalize_phone(new.phone);
  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."set_share_link_token_defaults"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  if new.account_id is null then
    new.account_id := public.current_context_id();
  end if;
  new.token := encode(extensions.gen_random_bytes(24), 'hex');
  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."set_thread_defaults"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if new.account_id is null and new.connection_id is null then
    new.account_id := public.current_context_id();
  end if;
  if new.connection_id is not null then
    perform public.demo_assert_same_active_run(
      array[
        (select household_account_id from public.connections where id = new.connection_id),
        (select shadchanus_account_id from public.connections where id = new.connection_id)
      ],
      'message thread'
    );
  end if;
  new.created_by_member_id := public.current_member_id();
  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."set_thread_participant_defaults"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_connection_id bigint;
begin
  if new.account_id is null and new.connection_id is null then
    select t.account_id, t.connection_id into v_account_id, v_connection_id
    from public.threads t where t.id = new.thread_id;
    new.account_id := v_account_id;
    new.connection_id := v_connection_id;
  end if;
  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."set_thread_visibility"("p_thread_id" bigint, "p_visibility" "text") RETURNS "public"."threads"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_thread public.threads;
begin
  if p_visibility not in ('open', 'private') then
    raise exception 'invalid thread visibility: %', p_visibility
      using errcode = 'invalid_parameter_value';
  end if;

  if not public.thread_is_readable(p_thread_id) then
    raise exception 'thread % not found or not readable in current context', p_thread_id
      using errcode = 'insufficient_privilege';
  end if;

  if not exists (
    select 1 from public.thread_participants tp
    where tp.thread_id = p_thread_id
      and tp.member_id = public.current_member_id()
  ) then
    raise exception 'only a listed participant of this thread may change its visibility'
      using errcode = 'insufficient_privilege';
  end if;

  update public.threads
  set visibility = p_visibility
  where id = p_thread_id
  returning * into v_thread;

  return v_thread;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."settle_message_notification"("p_id" bigint, "p_status" "text", "p_error" "text" DEFAULT NULL::"text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if p_status not in ('sent', 'failed', 'skipped') then
    raise exception 'invalid message_notification status: %', p_status
      using errcode = 'invalid_parameter_value';
  end if;

  update public.message_notifications
  set status = p_status,
      error = p_error,
      sent_at = case when p_status = 'sent' then now() else sent_at end
  where id = p_id
    and status = 'sending';
end;
$$;

CREATE OR REPLACE FUNCTION "public"."settle_task_notification"("p_id" bigint, "p_status" "text", "p_error" "text" DEFAULT NULL::"text", "p_next_attempt_at" timestamp with time zone DEFAULT NULL::timestamp with time zone, "p_claimed_at" timestamp with time zone DEFAULT NULL::timestamp with time zone) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if p_status not in ('sent', 'failed', 'pending') then
    raise exception 'invalid task_notification status: %', p_status
      using errcode = 'invalid_parameter_value';
  end if;

  update public.task_notifications
  set status = p_status,
      error = p_error,
      sent_at = case when p_status = 'sent' then now() else sent_at end,
      next_attempt_at = case when p_status = 'pending' then p_next_attempt_at else null end,
      claimed_at = case when p_status = 'pending' then null else claimed_at end
  where id = p_id
    and status = 'sending'
    and (p_claimed_at is null or claimed_at = p_claimed_at);
end;
$$;

CREATE OR REPLACE FUNCTION "public"."sever_child_grant"("p_grant_id" bigint) RETURNS "public"."child_grants"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_grant public.child_grants;
  v_actor_account_id bigint := public.current_context_id();
  v_target_account_id bigint;
  v_lock_account_id bigint;
  v_lock_accounts bigint[];
  v_member_role text;
begin
  select * into v_grant from public.child_grants where id = p_grant_id;

  if not found
     or v_actor_account_id is null
     or v_actor_account_id not in (v_grant.proposer_account_id, v_grant.grantee_account_id)
     or not exists (
    select 1 from public.account_members am
    where am.account_id = v_actor_account_id
      and am.user_id = auth.uid()
      and am.status = 'active'
      and am.role in ('parent_admin', 'self_manager')
  ) then
    raise exception 'child grant % not found', p_grant_id;
  end if;

  select account_id into v_target_account_id
  from public.singles
  where id = v_grant.target_single_id
  for share;
  v_lock_accounts := array[
    v_grant.proposer_account_id,
    v_grant.grantee_account_id,
    v_grant.severed_by_account_id,
    v_target_account_id,
    v_actor_account_id
  ];
  for v_lock_account_id in
    select distinct account_id
    from unnest(v_lock_accounts) requested(account_id)
    where account_id is not null
    order by account_id
  loop
    perform public.account_storage_lock(v_lock_account_id);
  end loop;
  perform public.demo_lock_account_axes(v_lock_accounts, 'update');

  select * into v_grant from public.child_grants where id = p_grant_id for update;
  if not found
     or v_actor_account_id is null
     or v_actor_account_id not in (v_grant.proposer_account_id, v_grant.grantee_account_id)
     or not exists (
    select 1 from public.account_members am
    where am.account_id = v_actor_account_id
      and am.user_id = auth.uid()
      and am.status = 'active'
      and am.role in ('parent_admin', 'self_manager')
  ) then
    raise exception 'child grant % not found', p_grant_id;
  end if;

  if v_grant.status <> 'accepted' then
    raise exception 'child grant % is not accepted (status %)', p_grant_id, v_grant.status
      using errcode = 'check_violation';
  end if;

  update public.child_grants
  set status = 'severed', severed_at = now(), severed_by_account_id = v_actor_account_id
  where id = p_grant_id
  returning * into v_grant;

  return v_grant;
end;
$$;

-- Read a shidduch's close_reason, tenant-scoped and hidden from the `single`
-- role. Called by 03_views.sql; declared here because `db diff` seeds this
-- file before the views and fails to provision its shadow database otherwise.
CREATE OR REPLACE FUNCTION "public"."shidduch_close_reason"("p_shidduchim_id" bigint) RETURNS "text"
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select s.close_reason
  from public.shidduchim s
  where s.id = p_shidduchim_id
    and s.account_id = public.current_context_id()
    and public.current_member_role() <> 'single';
$$;

-- FR63 — aggregate counts only, never used to filter, rank, score or match.
CREATE OR REPLACE FUNCTION "public"."shidduch_diligence_progress"("p_shidduchim_id" bigint) RETURNS "jsonb"
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_total bigint;
  v_contacted bigint;
begin
  select count(*) into v_total
  from public.reference_links
  where account_id = public.current_context_id()
    and shidduchim_id = p_shidduchim_id;

  select count(*) into v_contacted
  from public.reference_links
  where account_id = public.current_context_id()
    and shidduchim_id = p_shidduchim_id
    and call_status = 'answered';

  return jsonb_build_object(
    'contacted', v_contacted,
    'total', v_total,
    'outstanding', v_total - v_contacted
  );
end;
$$;

CREATE OR REPLACE FUNCTION "public"."shidduch_row"("p_shidduchim_id" bigint) RETURNS SETOF "public"."shidduchim"
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select
    s.id,
    s.account_id,
    s.created_at,
    s.single_id,
    s.shadchan_id,
    s.name_en,
    s.name_he,
    s.seminary_en,
    s.seminary_he,
    s.shul_en,
    s.shul_he,
    s.location_en,
    s.location_he,
    s.age,
    s.height,
    s.pipeline_state,
    s.first_suggested_by,
    s.first_suggested_at,
    s.redt_date,
    public.shidduch_close_reason(s.id),
    s.origin,
    s.owner_member_id,
    s.visibility,
    s.index,
    s.background,
    s.dob,
    s.existing_children_note,
    s.father_en,
    s.father_he,
    s.marital_status,
    s.mother_en,
    s.mother_he,
    s.kohen_status,
    s.person_gender,
    s.archived_at,
    s.suggested_by_name,
    s.suggested_by_phone
  from public.shidduchim s
  where s.id = p_shidduchim_id;
$$;

-- Child grants RLS decoupling (Story 13.3 follow-up): resolves a shidduchim
-- row's single_id via SECURITY DEFINER, bypassing the CALLER's own RLS on
-- shidduchim. The four sibling "readable via accepted grant" policies (on
-- resumes, resume_photos, shidduch_education, redts) used to resolve this FK
-- with a raw subquery against public.shidduchim — since that subquery ran
-- under the caller's shidduchim RLS, any future narrowing of shidduchim's OWN
-- grant policy would silently cascade and narrow all four sibling policies
-- too, with no test failure pointing at the actual cause. Pure refactor, no
-- behavior change: shidduchim's grant policy is unrestricted today, so the
-- raw subquery and this lookup return identical results. It returns only the
-- bare single_id FK, never row content, so granting `authenticated` execute
-- on it is not a new data-exposure surface.
CREATE OR REPLACE FUNCTION "public"."shidduch_single_id"("p_shidduchim_id" bigint) RETURNS bigint
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select s.single_id
  from public.shidduchim s
  where s.id = p_shidduchim_id;
$$;

CREATE OR REPLACE FUNCTION "public"."sweep_expired_ai_parse_attempts"() RETURNS integer
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_deleted integer;
begin
  delete from public.ai_parse_attempts
   where created_at < now() - interval '30 days';
  get diagnostics v_deleted = row_count;
  return v_deleted;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."sync_reference_identity_signals"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  insert into public.identity_signals (
    account_id, target_type, target_id,
    name_en_norm, name_he_norm, name_en_key, name_he_key,
    phone_norm, seminary_norm
  ) values (
    new.account_id, 'reference', new.id,
    public.normalize_identity_text(new.name_en),
    public.normalize_identity_text(new.name_he),
    public.identity_name_key(new.name_en),
    public.identity_name_key(new.name_he),
    public.normalize_phone(new.phone),
    public.normalize_identity_text(new.school)
  )
  on conflict (account_id, target_type, target_id) do update
  set name_en_norm = excluded.name_en_norm,
      name_he_norm = excluded.name_he_norm,
      name_en_key = excluded.name_en_key,
      name_he_key = excluded.name_he_key,
      phone_norm = excluded.phone_norm,
      seminary_norm = excluded.seminary_norm;

  return null;
end;
$$;

-- Reconcile parsed resume reference candidates into the canonical reference
-- identity/link tables. The account-scoped helper is callable by the guarded
-- migration as well as the authenticated wrapper below; EXECUTE privileges
-- are intentionally granted only on the wrapper in 06_grants.sql.
CREATE OR REPLACE FUNCTION "public"."reconcile_resume_references_for_account"("p_resume_id" bigint, "p_account_id" bigint) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_resume public.resumes;
  v_candidate jsonb;
  v_references jsonb;
  v_name_raw text;
  v_relationship text;
  v_phone_raw text;
  v_name_norm text;
  v_phone_norm text;
  v_candidate_key text;
  v_seen_keys text[] := array[]::text[];
  v_name_matches bigint[];
  v_phone_matches bigint[];
  v_combined_matches bigint[];
  v_reference_id bigint;
  v_link_id bigint;
  v_shidduchim_id bigint;
  v_created_references integer := 0;
  v_created_links integer := 0;
  v_reused_links integer := 0;
  v_skipped_ambiguous integer := 0;
  v_skipped_invalid integer := 0;
  v_candidate_limit constant integer := 50;
  v_candidate_count integer;
begin
  if p_resume_id is null or p_account_id is null then
    raise exception 'resume reference sync needs a resume and account'
      using errcode = 'invalid_parameter_value';
  end if;

  select * into v_resume
  from public.resumes r
  where r.id = p_resume_id and r.account_id = p_account_id;

  if not found then
    raise exception 'resume % is not in account %', p_resume_id, p_account_id
      using errcode = 'foreign_key_violation';
  end if;

  v_shidduchim_id := v_resume.shidduchim_id;
  if v_shidduchim_id is null then
    return jsonb_build_object(
      'resume_id', p_resume_id,
      'created_references', 0,
      'created_links', 0,
      'reused_links', 0,
      'skipped_ambiguous', 0,
      'skipped_invalid', 0
    );
  end if;

  if not exists (
    select 1
    from public.shidduchim s
    where s.id = v_shidduchim_id and s.account_id = p_account_id
  ) then
    raise exception 'shidduch % is not in account %', v_shidduchim_id, p_account_id
      using errcode = 'foreign_key_violation';
  end if;

  if jsonb_typeof(v_resume.sections -> 'references') = 'array' then
    v_references := v_resume.sections -> 'references';
  else
    v_references := '[]'::jsonb;
  end if;

  -- Bound JSON work before validating any candidate. Overflow is counted as
  -- invalid without expanding or inspecting the discarded tail.
  v_candidate_count := jsonb_array_length(v_references);
  v_skipped_invalid := greatest(v_candidate_count - v_candidate_limit, 0);

  for v_candidate in
    select candidate.value
    from jsonb_array_elements(v_references) with ordinality as candidate(value, ordinal)
    order by candidate.ordinal
    limit v_candidate_limit
  loop
    if jsonb_typeof(v_candidate) <> 'object' then
      v_skipped_invalid := v_skipped_invalid + 1;
      continue;
    end if;

    v_name_raw := nullif(btrim(v_candidate ->> 'name'), '');
    v_relationship := nullif(btrim(v_candidate ->> 'relationship'), '');
    v_phone_raw := nullif(btrim(v_candidate ->> 'phone'), '');

    -- The parser already enforces these limits, but the server reconciliation
    -- must stay safe when old rows or hand-authored JSON bypass that parser.
    if v_name_raw is null
       or length(v_name_raw) > 1000
       or length(coalesce(v_relationship, '')) > 1000
       or length(coalesce(v_phone_raw, '')) > 200 then
      v_skipped_invalid := v_skipped_invalid + 1;
      continue;
    end if;

    v_name_norm := public.normalize_identity_text(v_name_raw);
    v_phone_norm := public.normalize_phone(v_phone_raw);

    if v_phone_raw is not null and v_phone_norm is null then
      v_skipped_invalid := v_skipped_invalid + 1;
      continue;
    end if;

    -- A normalized one-character token is not a safe identity signal. A
    -- non-empty invalid/short phone was rejected above; only a genuinely
    -- blank phone is allowed to fall through to a name-only match.
    if v_name_norm is null or length(v_name_norm) < 2 then
      v_skipped_invalid := v_skipped_invalid + 1;
      continue;
    end if;

    v_candidate_key := v_name_norm || '|' || coalesce(v_phone_norm, '');
    if v_candidate_key = any(v_seen_keys) then
      continue;
    end if;
    v_seen_keys := array_append(v_seen_keys, v_candidate_key);

    v_reference_id := null;
    v_name_matches := null;
    v_phone_matches := null;
    v_combined_matches := null;

    select array_agg(r.id order by r.id)
      into v_name_matches
      from public."references" r
     where r.account_id = p_account_id
       and (r.name_norm_en = v_name_norm or r.name_norm_he = v_name_norm);

    if v_phone_norm is not null then
      select array_agg(r.id order by r.id)
        into v_phone_matches
        from public."references" r
       where r.account_id = p_account_id
         and r.phone_norm = v_phone_norm;

      select array_agg(r.id order by r.id)
        into v_combined_matches
        from public."references" r
       where r.account_id = p_account_id
         and r.phone_norm = v_phone_norm
         and (r.name_norm_en = v_name_norm or r.name_norm_he = v_name_norm);

      if coalesce(cardinality(v_combined_matches), 0) = 1 then
        v_reference_id := v_combined_matches[1];
      elsif coalesce(cardinality(v_combined_matches), 0) > 1 then
        v_skipped_ambiguous := v_skipped_ambiguous + 1;
        continue;
      elsif coalesce(cardinality(v_phone_matches), 0) = 1 then
        -- A unique phone is safe only when its stored name is blank or agrees
        -- with the supplied name. A conflicting phone/name pair is visibly
        -- unlinked rather than silently creating or choosing a person.
        if exists (
          select 1
          from public."references" r
          where r.id = v_phone_matches[1]
            and r.account_id = p_account_id
            and (
              (r.name_norm_en is null and r.name_norm_he is null)
              or r.name_norm_en = v_name_norm
              or r.name_norm_he = v_name_norm
            )
        ) then
          v_reference_id := v_phone_matches[1];
        else
          v_skipped_ambiguous := v_skipped_ambiguous + 1;
          continue;
        end if;
      elsif coalesce(cardinality(v_phone_matches), 0) > 1 then
        v_skipped_ambiguous := v_skipped_ambiguous + 1;
        continue;
      elsif coalesce(cardinality(v_name_matches), 0) > 0 then
        -- Name-only fallback is not safe when the candidate supplied a phone:
        -- it would turn a phone change or typo into an automatic merge.
        v_skipped_ambiguous := v_skipped_ambiguous + 1;
        continue;
      end if;
    else
      if coalesce(cardinality(v_name_matches), 0) = 1 then
        v_reference_id := v_name_matches[1];
      elsif coalesce(cardinality(v_name_matches), 0) > 1 then
        v_skipped_ambiguous := v_skipped_ambiguous + 1;
        continue;
      end if;
    end if;

    if v_reference_id is null then
      insert into public."references" (
        account_id, name_en, name_he, relationship, phone
      ) values (
        p_account_id,
        case when v_name_raw ~ '[א-ת]' then null else v_name_raw end,
        case when v_name_raw ~ '[א-ת]' then v_name_raw else null end,
        v_relationship,
        case when v_phone_norm is null then null else v_phone_raw end
      ) returning id into v_reference_id;
      v_created_references := v_created_references + 1;
    end if;

    -- Reuse an existing link exactly. In particular, do not repair its
    -- resume_id or relationship override: those are existing Diligence data.
    select rl.id into v_link_id
    from public.reference_links rl
    where rl.account_id = p_account_id
      and rl.reference_id = v_reference_id
      and rl.shidduchim_id = v_shidduchim_id
    limit 1;

    if v_link_id is not null then
      v_reused_links := v_reused_links + 1;
      continue;
    end if;

    insert into public.reference_links (
      account_id, reference_id, shidduchim_id, resume_id,
      call_status, relationship_override
    ) values (
      p_account_id, v_reference_id, v_shidduchim_id, p_resume_id,
      'not_started', v_relationship
    ) returning id into v_link_id;

    insert into public.interactions (
      account_id, target_type, target_id, scope, reference_link_id,
      kind, body, metadata
    ) values (
      p_account_id, 'reference', v_reference_id, 'shidduch', v_link_id,
      'link_created', null,
      jsonb_build_object(
        'shidduchim_id', v_shidduchim_id,
        'resume_id', p_resume_id,
        'source', 'resume_reference_sync'
      )
    );
    v_created_links := v_created_links + 1;
  end loop;

  return jsonb_build_object(
    'resume_id', p_resume_id,
    'created_references', v_created_references,
    'created_links', v_created_links,
    'reused_links', v_reused_links,
    'skipped_ambiguous', v_skipped_ambiguous,
    'skipped_invalid', v_skipped_invalid
  );
end;
$$;

CREATE OR REPLACE FUNCTION "public"."sync_resume_references_for_account"("p_resume_id" bigint, "p_account_id" bigint) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if p_account_id is null then
    raise exception 'resume reference sync needs an account'
      using errcode = 'invalid_parameter_value';
  end if;

  -- Every online caller serializes the whole account. This is intentionally
  -- the same lock key the trigger and migration use: identity creation can
  -- then never race across two suggestions, and the migration can release
  -- the session lock before moving to its next account.
  perform pg_advisory_xact_lock(
    hashtextextended(format('resume-reference-account:%s', p_account_id), 0)
  );

  return public.reconcile_resume_references_for_account(p_resume_id, p_account_id);
end;
$$;

CREATE OR REPLACE FUNCTION "public"."sync_resume_references"("p_resume_id" bigint) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_resume_account_id bigint;
begin
  v_account_id := public.current_context_id();
  if v_account_id is null then
    raise exception 'no active account context for resume reference sync'
      using errcode = 'insufficient_privilege';
  end if;

  if public.current_member_role() = 'single' then
    raise exception 'a single cannot reconcile resume references'
      using errcode = 'insufficient_privilege';
  end if;

  select r.account_id into v_resume_account_id
  from public.resumes r
  where r.id = p_resume_id;

  if v_resume_account_id is distinct from v_account_id then
    raise exception 'resume % not found in current account', p_resume_id
      using errcode = 'insufficient_privilege';
  end if;

  return public.sync_resume_references_for_account(p_resume_id, v_account_id);
end;
$$;

CREATE OR REPLACE FUNCTION "public"."sync_resume_references_after_change"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if tg_op = 'UPDATE' and new.sections is not distinct from old.sections then
    return new;
  end if;

  begin
    perform public.sync_resume_references_for_account(new.id, new.account_id);
  exception when others then
    -- A filing must never fail because reconciliation is unavailable. Keep
    -- the notice aggregate-safe: no resume id, name, phone, or note content.
    raise notice 'resume reference sync trigger skipped one resume, SQLSTATE %', sqlstate;
  end;

  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."sync_shidduch_identity_signals"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  insert into public.identity_signals (
    account_id, target_type, target_id,
    name_en_norm, name_he_norm, name_en_key, name_he_key,
    parents_norm, seminary_norm, shul_norm, location_norm
  ) values (
    new.account_id, 'shidduch', new.id,
    public.normalize_identity_text(new.name_en),
    public.normalize_identity_text(new.name_he),
    public.identity_name_key(new.name_en),
    public.identity_name_key(new.name_he),
    public.normalize_identity_text(nullif(trim(
      coalesce(new.father_en, new.father_he, '') || ' ' ||
      coalesce(new.mother_en, new.mother_he, '')
    ), '')),
    public.normalize_identity_text(coalesce(new.seminary_en, new.seminary_he)),
    public.normalize_identity_text(coalesce(new.shul_en, new.shul_he)),
    public.normalize_identity_text(coalesce(new.location_en, new.location_he))
  )
  on conflict (account_id, target_type, target_id) do update
  set name_en_norm = excluded.name_en_norm,
      name_he_norm = excluded.name_he_norm,
      name_en_key = excluded.name_en_key,
      name_he_key = excluded.name_he_key,
      parents_norm = excluded.parents_norm,
      seminary_norm = excluded.seminary_norm,
      shul_norm = excluded.shul_norm,
      location_norm = excluded.location_norm;

  return null;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."sync_task_target"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  if new.target_id is null then
    raise exception 'a task needs a target: set target_type + target_id'
      using errcode = 'not_null_violation';
  end if;

  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."thread_is_readable"("p_thread_id" bigint) RETURNS boolean
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_thread public.threads;
begin
  select * into v_thread from public.threads where id = p_thread_id;
  if not found then
    return false;
  end if;

  if v_thread.account_id is not null then
    -- `is distinct from`, not `<>`: a NULL current_context_id() (no active
    -- context) must deny, not silently fall through to `true` the way a
    -- NULL-yielding `<>` comparison would inside an `if`.
    if v_thread.account_id is distinct from public.current_context_id() then
      return false;
    end if;
  else
    -- Story 7.4 (AC-4, AC-9): the connection axis. Requires the caller's
    -- active context to be a member of THIS connection, with
    -- `status = 'accepted'` — ending a connection ends every read on its
    -- threads, even for participants unchanged since before the end
    -- (Dev Notes, "Why the ended case is called out separately").
    if not public.connection_is_active_for_caller(v_thread.connection_id) then
      return false;
    end if;
  end if;

  return public.thread_visibility_permits(p_thread_id);
end;
$$;

CREATE OR REPLACE FUNCTION "public"."thread_visibility_permits"("p_thread_id" bigint) RETURNS boolean
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_thread public.threads;
begin
  select * into v_thread from public.threads where id = p_thread_id;
  if not found then
    return false;
  end if;

  -- Story 7.3 (AC-2, AC-3, AC-6): private beats scope AND beats the
  -- dignity-floor branch below — this IS the whole answer for a private
  -- thread, nothing else narrows or widens it.
  if v_thread.visibility = 'private' then
    return exists (
      select 1
      from public.thread_participants tp
      where tp.thread_id = p_thread_id
        and tp.member_id = public.current_member_id()
    );
  end if;

  if v_thread.subject_type = 'shidduch' and public.current_member_role() = 'single' then
    return exists (
      select 1
      from public.shidduchim s
      where s.id = v_thread.subject_id
        and s.archived_at is null
        and s.visibility = 'shared'
        and public.is_single_visible_state(s.pipeline_state)
        and exists (
          select 1 from public.singles c
          where c.id = s.single_id and c.member_id = public.current_member_id()
        )
    );
  end if;

  return true;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."transition_shidduch"("p_id" bigint, "p_from" "public"."pipeline_state", "p_to" "public"."pipeline_state", "p_close_reason" "text" DEFAULT NULL::"text") RETURNS SETOF "public"."shidduchim"
    SECURITY DEFINER
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_role text;
  v_service_role boolean;
  v_current public.pipeline_state;
  v_close_reason text;
  v_row public.shidduchim;
begin
  v_service_role := coalesce(auth.role(), '') = 'service_role';
  v_account_id := public.current_context_id();
  v_role := public.current_member_role();

  -- 5xr deliberately removed authenticated INSERT/DELETE/UPDATE on the base
  -- table. SECURITY DEFINER is the RPC-only write door; these checks restate
  -- the old UPDATE RLS policy before the definer writes, so the door does not
  -- widen account, role, grant, or halachic visibility.
  select s.* into v_row
  from public.shidduchim s
  where s.id = p_id;

  if not found then
    raise exception 'shidduch % not found', p_id;
  end if;

  if not v_service_role then
    if auth.uid() is null or v_account_id is null or v_role is null
       or v_role = 'single' then
      raise exception 'shidduch % not found', p_id;
    end if;

    if v_row.account_id is distinct from v_account_id then
      if not exists (
        select 1 from public.child_grants g
        where g.status = 'accepted'
          and g.access_level = 'edit'
          and g.grantee_account_id = v_account_id
          and g.target_single_id = v_row.single_id
      ) or v_row.account_id is distinct from (
        select g.proposer_account_id
        from public.child_grants g
        where g.status = 'accepted'
          and g.access_level = 'edit'
          and g.grantee_account_id = v_account_id
          and g.target_single_id = v_row.single_id
        limit 1
      ) then
        raise exception 'shidduch % not found', p_id;
      end if;
    end if;

    if coalesce(public.shidduch_has_known_halachic_conflict(
      v_row.single_id,
      v_row.person_gender,
      v_row.kohen_status,
      v_row.marital_status
    ), false) then
      raise exception 'shidduch % not found', p_id;
    end if;
  end if;

  -- Lock and re-read after the policy-equivalent checks. account_id is
  -- immutable to authenticated callers, and the trigger still enforces the
  -- legal transition graph on the locked row.
  select s.* into v_row
  from public.shidduchim s
  where s.id = p_id
  for update;

  if not found then
    raise exception 'shidduch % not found', p_id;
  end if;

  -- Re-evaluate the policy-equivalent authorization while holding the row
  -- lock. A grant, membership role, or account association may have changed
  -- while the first check waited for this lock.
  if not v_service_role then
    v_account_id := public.current_context_id();
    v_role := public.current_member_role();
    if auth.uid() is null or v_account_id is null or v_role is null
       or v_role = 'single' then
      raise exception 'shidduch % not found', p_id;
    end if;

    if v_row.account_id is distinct from v_account_id then
      if not exists (
        select 1 from public.child_grants g
        where g.status = 'accepted'
          and g.access_level = 'edit'
          and g.grantee_account_id = v_account_id
          and g.target_single_id = v_row.single_id
      ) or v_row.account_id is distinct from (
        select g.proposer_account_id
        from public.child_grants g
        where g.status = 'accepted'
          and g.access_level = 'edit'
          and g.grantee_account_id = v_account_id
          and g.target_single_id = v_row.single_id
        limit 1
      ) then
        raise exception 'shidduch % not found', p_id;
      end if;
    end if;

    if coalesce(public.shidduch_has_known_halachic_conflict(
      v_row.single_id,
      v_row.person_gender,
      v_row.kohen_status,
      v_row.marital_status
    ), false) then
      raise exception 'shidduch % not found', p_id;
    end if;
  end if;

  v_current := v_row.pipeline_state;

  if v_current is distinct from p_from then
    raise exception 'stale transition: shidduch % is in state %, not %', p_id, v_current, p_from
      using errcode = 'serialization_failure';
  end if;

  if p_from is not distinct from p_to then
    return query select * from public.shidduch_row(p_id);
    return;
  end if;

  if not exists (
    select 1 from public.pipeline_transitions t
    where t.from_state = p_from and t.to_state = p_to
  ) then
    raise exception 'illegal pipeline transition: % -> %', p_from, p_to
      using errcode = 'check_violation';
  end if;

  -- SECURITY DEFINER can read the protected close_reason value directly.
  -- shidduch_row() remains the return projection, preserving its existing
  -- account-scoped close_reason behavior for accepted child grants.
  v_close_reason := v_row.close_reason;

  update public.shidduchim
  set pipeline_state = p_to,
      close_reason = case
        when p_to in ('for_sure_not', 'yes', 'unsure', 'no') then coalesce(p_close_reason, v_close_reason)
        else null
      end
  where id = p_id;

  if not found then
    return;
  end if;

  return query select * from public.shidduch_row(p_id);
end;
$$;

CREATE OR REPLACE FUNCTION "public"."undo_shidduch"("p_id" bigint) RETURNS SETOF "public"."shidduchim"
    SECURITY DEFINER
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
  v_role text;
  v_member_id bigint;
  v_service_role boolean;
  v_shidduch_account_id bigint;
  v_shidduch_single_id bigint;
  v_lock_account_id bigint;
  v_lock_accounts bigint[];
  v_row public.shidduchim;
  v_transition public.shidduch_stage_transitions;
  v_latest public.shidduch_stage_transitions;
begin
  v_service_role := coalesce(auth.role(), '') = 'service_role';
  v_account_id := public.current_context_id();
  v_role := public.current_member_role();
  v_member_id := public.current_member_id();

  -- A missing active context includes anonymous and pending memberships.  The
  -- demo fence below is shared with other customer writes: a clearing/expired
  -- demo must not accept a stale browser undo.
  if v_account_id is null
     or (not v_service_role and (auth.uid() is null or v_role is null or v_role = 'single')) then
    raise exception 'undo is not available for shidduch %', p_id
      using errcode = 'insufficient_privilege';
  end if;

  select s.account_id, s.single_id
  into v_shidduch_account_id, v_shidduch_single_id
  from public.shidduchim s
  where s.id = p_id;

  if not found then
    raise exception 'shidduch % not found', p_id;
  end if;

  -- Match account_storage_cleanup_fence(): all target-account parent rows
  -- (singles, then shidduchim in id order) come before any account lock. This
  -- preserves the purge/undo order. Once those parents are held, take every
  -- account involved by this shidduch (the caller, owner, and all accepted
  -- grant endpoints for its target single) in ascending id order. The
  -- advisory fences and account rows are acquired in separate ordered passes,
  -- matching account_storage_cleanup_fence() and preventing an
  -- owner/caller/grant-endpoint lock cycle.
  perform 1
  from public.singles
  where account_id = v_shidduch_account_id
  order by id
  for update;
  perform 1
  from public.shidduchim
  where account_id = v_shidduch_account_id
  order by id
  for update;

  select array_agg(lock_account_id order by lock_account_id)
  into v_lock_accounts
  from (
    select distinct lock_account_id
    from (
      select v_shidduch_account_id as lock_account_id
      union all
      select v_account_id
      union all
      select g.proposer_account_id
      from public.child_grants g
      where g.target_single_id = v_shidduch_single_id
        and g.status = 'accepted'
      union all
      select g.grantee_account_id
      from public.child_grants g
      where g.target_single_id = v_shidduch_single_id
        and g.status = 'accepted'
      union all
      select g.severed_by_account_id
      from public.child_grants g
      where g.target_single_id = v_shidduch_single_id
        and g.status = 'accepted'
    ) as lock_accounts(lock_account_id)
    where lock_account_id is not null
  ) ordered_accounts;

  for v_lock_account_id in
    select unnest(coalesce(v_lock_accounts, array[]::bigint[]))
    order by 1
  loop
    perform public.account_storage_lock(v_lock_account_id);
  end loop;
  perform public.demo_lock_account_axes(v_lock_accounts, 'update');

  -- demo_storage_write_fence() takes the caller account row FOR KEY SHARE. It
  -- runs after the parent-first locks, advisory fences, and account rows, so
  -- it cannot invert the deterministic account order.
  if not public.demo_storage_write_fence(v_account_id) then
    raise exception 'undo is not available for shidduch %', p_id
      using errcode = 'insufficient_privilege';
  end if;

  select s.* into v_row
  from public.shidduchim s
  where s.id = p_id
  for update;

  if not found then
    raise exception 'shidduch % not found', p_id;
  end if;

  -- Re-read the caller and authorization while holding both locks.  This is
  -- intentionally the same owner/accepted-edit-grant/halachic gate as
  -- transition_shidduch(), not a broader "can see the row" check.
  if not v_service_role then
    v_account_id := public.current_context_id();
    v_role := public.current_member_role();
    v_member_id := public.current_member_id();

    if auth.uid() is null or v_account_id is null or v_role is null
       or v_role = 'single'
       or not public.demo_storage_write_fence(v_account_id) then
      raise exception 'undo is not available for shidduch %', p_id
        using errcode = 'insufficient_privilege';
    end if;

    if v_row.account_id is distinct from v_account_id then
      if not exists (
        select 1 from public.child_grants g
        where g.status = 'accepted'
          and g.access_level = 'edit'
          and g.grantee_account_id = v_account_id
          and g.target_single_id = v_row.single_id
      ) or v_row.account_id is distinct from (
        select g.proposer_account_id
        from public.child_grants g
        where g.status = 'accepted'
          and g.access_level = 'edit'
          and g.grantee_account_id = v_account_id
          and g.target_single_id = v_row.single_id
        limit 1
      ) then
        raise exception 'undo is not available for shidduch %', p_id
          using errcode = 'insufficient_privilege';
      end if;
    end if;

    if coalesce(public.shidduch_has_known_halachic_conflict(
      v_row.single_id,
      v_row.person_gender,
      v_row.kohen_status,
      v_row.marital_status
    ), false) then
      raise exception 'undo is not available for shidduch %', p_id
        using errcode = 'insufficient_privilege';
    end if;
  end if;

  -- Reverse the newest forward transition that has not already been undone.
  -- The actor is intentionally not part of this selection: every person who
  -- can move this suggestion today can correct its latest step.  Undo rows
  -- are linked by undo_of_id and are excluded, so repeated calls walk one
  -- step at a time through the preserved forward history.
  select h.* into v_latest
  from public.shidduch_stage_transitions h
  where h.shidduch_id = p_id
    and h.undone_at is null
    and h.undo_of_id is null
  order by h.id desc
  limit 1
  for update;

  if not found then
    return query select * from public.shidduch_row(p_id);
    return;
  end if;

  v_transition := v_latest;

  if v_row.pipeline_state is distinct from v_transition.to_state
     or v_row.close_reason is distinct from v_transition.produced_close_reason then
    raise exception 'undo is not available for shidduch %', p_id;
  end if;

  insert into public.shidduch_stage_undo_context (
    transaction_id,
    shidduch_id,
    transition_id,
    actor_member_id,
    from_state,
    to_state
  ) values (
    txid_current(),
    p_id,
    v_transition.id,
    v_member_id,
    v_transition.to_state,
    v_transition.from_state
  );

  update public.shidduchim
  set pipeline_state = v_transition.from_state,
      close_reason = v_transition.previous_close_reason
  where id = p_id
    and pipeline_state = v_transition.to_state
    and close_reason is not distinct from v_transition.produced_close_reason;

  if not found then
    raise exception 'undo is not available for shidduch %', p_id;
  end if;

  update public.shidduch_stage_transitions
  set undone_at = clock_timestamp()
  where id = v_transition.id
    and undone_at is null;

  if not found then
    raise exception 'undo is not available for shidduch %', p_id;
  end if;

  delete from public.shidduch_stage_undo_context
  where transaction_id = txid_current()
    and shidduch_id = p_id;

  return query select * from public.shidduch_row(p_id);
end;
$$;

-- Read-only companion for the Overview action. It repeats the same
-- owner/accepted-edit-grant/halachic gate as transition_shidduch(), while
-- keeping the account-owned history table private from accepted child
-- accounts. An empty result means there is no step left to reverse.
CREATE OR REPLACE FUNCTION "public"."latest_reversible_shidduch_stage"("p_id" bigint)
RETURNS TABLE("from_state" "public"."pipeline_state", "to_state" "public"."pipeline_state")
LANGUAGE "plpgsql" STABLE SECURITY DEFINER
SET "search_path" TO ''
AS $$
declare
  v_account_id bigint := public.current_context_id();
  v_role text := public.current_member_role();
  v_service_role boolean := coalesce(auth.role(), '') = 'service_role';
  v_row public.shidduchim;
begin
  select s.* into v_row
  from public.shidduchim s
  where s.id = p_id;

  if not found then
    return;
  end if;

  if not v_service_role then
    if auth.uid() is null or v_account_id is null or v_role is null
       or v_role = 'single'
       or (
         v_row.account_id is distinct from v_account_id
         and (
           not exists (
             select 1 from public.child_grants g
             where g.status = 'accepted'
               and g.access_level = 'edit'
               and g.grantee_account_id = v_account_id
               and g.target_single_id = v_row.single_id
           )
           or v_row.account_id is distinct from (
             select g.proposer_account_id
             from public.child_grants g
             where g.status = 'accepted'
               and g.access_level = 'edit'
               and g.grantee_account_id = v_account_id
               and g.target_single_id = v_row.single_id
             limit 1
           )
         )
       )
       or coalesce(public.shidduch_has_known_halachic_conflict(
         v_row.single_id,
         v_row.person_gender,
         v_row.kohen_status,
         v_row.marital_status
       ), false) then
      return;
    end if;
  end if;

  return query
  select h.from_state, h.to_state
  from public.shidduch_stage_transitions h
  where h.shidduch_id = p_id
    and h.undone_at is null
    and h.undo_of_id is null
    and v_row.pipeline_state = h.to_state
    and v_row.close_reason is not distinct from h.produced_close_reason
  order by h.id desc
  limit 1;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."trial_to_paid_conversion"() RETURNS numeric
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_trial_started bigint;
  v_active_subscriptions bigint;
begin
  select count(*) into v_trial_started
  from public.accounts
  where trial_end is not null;

  if v_trial_started = 0 then
    return 0;
  end if;

  select count(*) into v_active_subscriptions
  from public.accounts
  where subscription_status = 'active'
    and plan is not null;

  return round((v_active_subscriptions::numeric / v_trial_started::numeric) * 100, 2);
end;
$$;

-- Story 13.x (access tiers): lets a proposer upgrade/downgrade an existing
-- collaborator's access_level without a full sever+regrant+re-accept round
-- trip. Proposer-only (mirrors revoke_child_grant/sever_child_grant's
-- ownership check) and restricted to status = 'accepted' — changing the
-- level of a pending, severed, revoked or expired grant makes no sense,
-- mirroring sever_child_grant's own status guard.
CREATE OR REPLACE FUNCTION "public"."update_child_grant_access"("p_grant_id" bigint, "p_access_level" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_grant public.child_grants;
  v_actor_account_id bigint := public.current_context_id();
  v_target_account_id bigint;
  v_lock_account_id bigint;
  v_lock_accounts bigint[];
begin
  if p_access_level not in ('read', 'comment', 'edit') then
    raise exception 'access_level must be one of read, comment, edit (got %)', p_access_level
      using errcode = 'check_violation';
  end if;

  select * into v_grant from public.child_grants where id = p_grant_id;

  if not found
     or v_actor_account_id is null
     or v_actor_account_id <> v_grant.proposer_account_id
     or not exists (
    select 1 from public.account_members am
    where am.account_id = v_actor_account_id
      and am.user_id = auth.uid()
      and am.status = 'active'
      and am.role in ('parent_admin', 'self_manager')
  ) then
    raise exception 'child grant % not found', p_grant_id;
  end if;

  select account_id into v_target_account_id
  from public.singles
  where id = v_grant.target_single_id
  for share;
  v_lock_accounts := array[
    v_grant.proposer_account_id,
    v_grant.grantee_account_id,
    v_grant.severed_by_account_id,
    v_target_account_id,
    v_actor_account_id
  ];
  for v_lock_account_id in
    select distinct account_id
    from unnest(v_lock_accounts) requested(account_id)
    where account_id is not null
    order by account_id
  loop
    perform public.account_storage_lock(v_lock_account_id);
  end loop;
  perform public.demo_lock_account_axes(v_lock_accounts, 'update');

  select * into v_grant from public.child_grants where id = p_grant_id for update;
  if not found
     or v_actor_account_id is null
     or v_actor_account_id <> v_grant.proposer_account_id
     or not exists (
    select 1 from public.account_members am
    where am.account_id = v_actor_account_id
      and am.user_id = auth.uid()
      and am.status = 'active'
      and am.role in ('parent_admin', 'self_manager')
  ) then
    raise exception 'child grant % not found', p_grant_id;
  end if;

  if v_grant.status <> 'accepted' then
    raise exception 'child grant % is not accepted (status %)', p_grant_id, v_grant.status
      using errcode = 'check_violation';
  end if;

  update public.child_grants
  set access_level = p_access_level
  where id = p_grant_id;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."validate_task_assignee"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  if new.member_id is null then
    return new;
  end if;

  if not public.is_deliverable_member(new.member_id, new.account_id) then
    raise exception 'member % is not an active, enabled member of account %',
      new.member_id, new.account_id
      using errcode = 'check_violation';
  end if;

  return new;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."verify_purge_request"("p_token" "text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_row public.purge_requests;
begin
  select * into v_row
  from public.purge_requests
  where verification_token = p_token
  for update;

  if not found then
    return jsonb_build_object('verified', false);
  end if;

  if v_row.expires_at <= now() then
    return jsonb_build_object('verified', false);
  end if;

  if v_row.status <> 'pending' or v_row.verified_at is not null then
    return jsonb_build_object('verified', false);
  end if;

  update public.purge_requests
  set status = 'verified', verified_at = now()
  where id = v_row.id;

  return jsonb_build_object('verified', true);
end;
$$;

-- =====================================================================
-- Official onboarding demo lifecycle fencing
-- =====================================================================
-- These functions are the only lifecycle writers. Edge Functions call them
-- through the service-role client; authenticated callers receive no execute
-- grant. Row locks plus token/epoch compare-and-swap close the race between a
-- long seed, a clear, and an admin reseed.

CREATE OR REPLACE FUNCTION public.demo_assert_empty_account(p_account_id bigint)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not exists (
    select 1 from public.accounts
    where id = p_account_id and kind = 'household'
  ) then
    raise exception 'demo root account % must be a household context', p_account_id
      using errcode = 'check_violation';
  end if;

  if exists (select 1 from public.singles where account_id = p_account_id)
     or exists (select 1 from public.single_preferences where account_id = p_account_id)
     or exists (select 1 from public.single_notes where account_id = p_account_id)
     or exists (select 1 from public.shadchanim where account_id = p_account_id)
     or exists (select 1 from public.references where account_id = p_account_id)
     or exists (select 1 from public.shidduchim where account_id = p_account_id)
     or exists (select 1 from public.inbox_items where account_id = p_account_id)
     or exists (select 1 from public.message_notifications where account_id = p_account_id)
     or exists (select 1 from public.task_notifications where account_id = p_account_id)
     or exists (select 1 from public.messages where account_id = p_account_id)
     or exists (select 1 from public.threads where account_id = p_account_id)
     or exists (select 1 from public.thread_participants where account_id = p_account_id)
     or exists (select 1 from public.tasks where account_id = p_account_id)
     or exists (select 1 from public.reference_links where account_id = p_account_id)
     or exists (select 1 from public.redts where account_id = p_account_id)
     or exists (select 1 from public.shidduch_education where account_id = p_account_id)
     or exists (select 1 from public.resume_photos where account_id = p_account_id)
     or exists (select 1 from public.resumes where account_id = p_account_id)
     or exists (select 1 from public.entity_files where account_id = p_account_id)
     or exists (select 1 from public.medical_notes where account_id = p_account_id)
     or exists (select 1 from public.shidduchim_external_links where account_id = p_account_id)
     or exists (select 1 from public.date_records where account_id = p_account_id)
     or exists (select 1 from public.interactions where account_id = p_account_id)
     or exists (select 1 from public.identity_signals where account_id = p_account_id)
     or exists (select 1 from public.listing_withdrawal_locks where account_id = p_account_id)
     or exists (select 1 from public.listings where account_id = p_account_id)
     or exists (select 1 from public.invites where account_id = p_account_id)
     or exists (select 1 from public.analytics_events where account_id = p_account_id)
     or exists (select 1 from public.trusted_senders where account_id = p_account_id)
     or exists (select 1 from public.share_links where account_id = p_account_id)
     or exists (
       select 1 from public.connections
       where household_account_id = p_account_id
          or shadchanus_account_id = p_account_id
     )
     or exists (
       select 1 from public.connection_invites
       where inviter_account_id = p_account_id
          or accepted_by_account_id = p_account_id
     )
     or exists (
       select 1 from public.child_grants
       where proposer_account_id = p_account_id
          or grantee_account_id = p_account_id
     )
     or exists (
       select 1 from public.messages m
       join public.connections c on c.id = m.connection_id
       where c.household_account_id = p_account_id
          or c.shadchanus_account_id = p_account_id
     )
     or exists (
       select 1 from public.threads t
       join public.connections c on c.id = t.connection_id
       where c.household_account_id = p_account_id
          or c.shadchanus_account_id = p_account_id
     )
     or exists (
       select 1 from public.thread_participants tp
       join public.connections c on c.id = tp.connection_id
       where c.household_account_id = p_account_id
          or c.shadchanus_account_id = p_account_id
     )
     or exists (
       select 1 from public.message_notifications mn
       join public.connections c on c.id = mn.connection_id
       where c.household_account_id = p_account_id
          or c.shadchanus_account_id = p_account_id
     )
     or exists (
       select 1
       from storage.objects
       where bucket_id in ('documents', 'entity-files', 'attachments')
         and (name = p_account_id::text or name like p_account_id::text || '/%')
     ) then
    raise exception 'demo root account % is not empty', p_account_id
      using errcode = 'check_violation';
  end if;
end;
$function$
;

CREATE OR REPLACE FUNCTION "public"."demo_run_lease_is_current"(
  "p_run_id" bigint,
  "p_lease_token" text,
  "p_operation" text DEFAULT NULL::text
) RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select exists (
    select 1 from public.demo_runs
    where id = p_run_id
      and lease_token = p_lease_token
      and (p_operation is null or operation = p_operation)
      and status in ('seeding', 'clearing')
      and lease_expires_at > now()
  );
$$;

CREATE OR REPLACE FUNCTION "public"."heartbeat_demo_run"(
  "p_run_id" bigint,
  "p_lease_token" text,
  "p_operation" text
) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_run public.demo_runs;
begin
  update public.demo_runs
  set updated_at = now(), lease_expires_at = now() + interval '15 minutes'
  where id = p_run_id
    and lease_token = p_lease_token
    and operation = p_operation
    and status in ('seeding', 'clearing')
    and lease_expires_at > now()
  returning * into v_run;

  if not found then
    raise exception 'demo run % lease is stale or fenced', p_run_id
      using errcode = 'serialization_failure';
  end if;

  return jsonb_build_object(
    'run_id', v_run.id,
    'lease_epoch', v_run.lease_epoch,
    'lease_expires_at', v_run.lease_expires_at
  );
end;
$$;

CREATE OR REPLACE FUNCTION public.create_demo_companion_context(p_run_id bigint, p_lease_token text, p_context_key text, p_name text, p_kind text)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_run public.demo_runs;
  v_account_id bigint;
begin
  select * into v_run from public.demo_runs where id = p_run_id for update;
  if not found or v_run.lease_token is distinct from p_lease_token
     or v_run.operation <> 'seed' or v_run.status <> 'seeding'
     or v_run.lease_expires_at <= now() then
    raise exception 'demo run % lease is stale or fenced', p_run_id
      using errcode = 'serialization_failure';
  end if;

  select account_id into v_account_id
  from public.demo_run_accounts
  where run_id = p_run_id and context_key = p_context_key;
  if found then
    return v_account_id;
  end if;

  if p_kind not in ('household', 'shadchanus') then
    raise exception 'invalid demo companion kind %', p_kind
      using errcode = 'check_violation';
  end if;

  insert into public.accounts (name, kind)
  values (p_name, p_kind)
  returning id into v_account_id;

  insert into public.demo_run_accounts (
    run_id, account_id, context_key, context_kind, is_root
  ) values (
    p_run_id, v_account_id, p_context_key, p_kind, false
  );
  return v_account_id;
end;
$function$;

CREATE OR REPLACE FUNCTION "public"."create_demo_actor_intent"(
  "p_run_id" bigint,
  "p_lease_token" text,
  "p_actor_key" text,
  "p_expected_email" text
) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_intent public.demo_run_actor_intents;
begin
  if not public.demo_run_lease_is_current(p_run_id, p_lease_token, 'seed') then
    raise exception 'demo run % lease is stale or fenced', p_run_id
      using errcode = 'serialization_failure';
  end if;

  insert into public.demo_run_actor_intents (
    run_id, actor_key, expected_email, state
  ) values (p_run_id, p_actor_key, p_expected_email, 'pending')
  on conflict (run_id, actor_key) do update
    set expected_email = excluded.expected_email,
        updated_at = now()
    where public.demo_run_actor_intents.state = 'pending'
  returning * into v_intent;

  if not found then
    select * into v_intent
    from public.demo_run_actor_intents
    where run_id = p_run_id and actor_key = p_actor_key;
  end if;

  return jsonb_build_object(
    'intent_id', v_intent.id,
    'actor_key', v_intent.actor_key,
    'expected_email', v_intent.expected_email,
    'state', v_intent.state,
    'auth_user_id', v_intent.auth_user_id
  );
end;
$$;

CREATE OR REPLACE FUNCTION "public"."reconcile_demo_actor"(
  "p_run_id" bigint,
  "p_lease_token" text,
  "p_actor_key" text,
  "p_user_id" uuid,
  "p_operation" text DEFAULT 'seed'::text
) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_intent public.demo_run_actor_intents;
begin
  if p_operation not in ('seed', 'clear')
     or not public.demo_run_lease_is_current(p_run_id, p_lease_token, p_operation) then
    raise exception 'demo run % lease is stale or fenced', p_run_id
      using errcode = 'serialization_failure';
  end if;

  select * into v_intent
  from public.demo_run_actor_intents
  where run_id = p_run_id and actor_key = p_actor_key
  for update;
  if not found then
    raise exception 'demo actor intent % not found', p_actor_key
      using errcode = 'foreign_key_violation';
  end if;

  if v_intent.auth_user_id is not null
     and v_intent.auth_user_id is distinct from p_user_id then
    raise exception 'demo actor intent % already reconciled', p_actor_key
      using errcode = 'unique_violation';
  end if;

  update public.demo_run_actor_intents
  set auth_user_id = p_user_id, state = 'reconciled', updated_at = now()
  where id = v_intent.id;

  insert into public.demo_run_users (run_id, user_id, actor_key)
  values (p_run_id, p_user_id, p_actor_key)
  on conflict (run_id, actor_key) do update set user_id = excluded.user_id;

  return jsonb_build_object(
    'run_id', p_run_id,
    'actor_key', p_actor_key,
    'user_id', p_user_id
  );
end;
$$;

CREATE OR REPLACE FUNCTION "public"."confirm_demo_actor_absent"(
  "p_run_id" bigint,
  "p_lease_token" text,
  "p_actor_key" text,
  "p_operation" text DEFAULT 'clear'::text
) RETURNS void
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if p_operation not in ('seed', 'clear')
     or not public.demo_run_lease_is_current(p_run_id, p_lease_token, p_operation) then
    raise exception 'demo run % lease is stale or fenced', p_run_id
      using errcode = 'serialization_failure';
  end if;

  update public.demo_run_actor_intents
  set state = 'confirmed_absent', auth_user_id = null, updated_at = now()
  where run_id = p_run_id
    and actor_key = p_actor_key
    and state = 'pending'
    and auth_user_id is null;
  if not found then
    -- A prior retry may already have durably confirmed absence.  Any other
    -- state is not silently rewritten because it could identify a real actor.
    if not exists (
      select 1 from public.demo_run_actor_intents
      where run_id = p_run_id and actor_key = p_actor_key and state = 'confirmed_absent'
    ) then
      raise exception 'demo actor intent % is not pending', p_actor_key
        using errcode = 'unique_violation';
    end if;
  end if;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."register_demo_auth_cleanup"(
  "p_run_id" bigint,
  "p_lease_token" text,
  "p_actor_key" text,
  "p_resolved_user_id" uuid,
  "p_expected_email" text,
  "p_operation" text DEFAULT 'clear'::text
) RETURNS void
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_run public.demo_runs;
  v_expected_email extensions.citext;
begin
  select * into v_run from public.demo_runs where id = p_run_id for update;
  if not found
     or p_operation not in ('seed', 'clear')
     or v_run.lease_token is distinct from p_lease_token
     or v_run.operation is distinct from p_operation
     or (p_operation = 'seed' and v_run.status <> 'seeding')
     or (p_operation = 'clear' and v_run.status <> 'clearing')
     or v_run.lease_expires_at is null or v_run.lease_expires_at <= now() then
    raise exception 'demo run % lease is stale or fenced', p_run_id
      using errcode = 'serialization_failure';
  end if;

  select expected_email into v_expected_email
  from public.demo_run_actor_intents
  where run_id = p_run_id and actor_key = p_actor_key;
  if not found or lower(v_expected_email::text) <> lower(p_expected_email)
     or not exists (
       select 1 from public.demo_run_users
       where run_id = p_run_id and actor_key = p_actor_key
         and user_id = p_resolved_user_id
     ) and not exists (
       select 1 from public.demo_run_actor_intents
       where run_id = p_run_id and actor_key = p_actor_key
         and auth_user_id = p_resolved_user_id
     ) then
    raise exception 'demo auth cleanup identity is not exactly registered'
      using errcode = 'foreign_key_violation';
  end if;

  insert into public.demo_run_auth_cleanup (
    run_id, actor_key, resolved_user_id, expected_email, state
  ) values (
    p_run_id, p_actor_key, p_resolved_user_id, p_expected_email, 'deleting'
  )
  on conflict (run_id, actor_key) do update
    set resolved_user_id = excluded.resolved_user_id,
        expected_email = excluded.expected_email,
        state = case when public.demo_run_auth_cleanup.state = 'deleted'
          then 'deleted' else 'deleting' end,
        updated_at = now();
end;
$$;

CREATE OR REPLACE FUNCTION "public"."mark_demo_auth_deleted"(
  "p_run_id" bigint,
  "p_lease_token" text,
  "p_actor_key" text,
  "p_resolved_user_id" uuid,
  "p_operation" text DEFAULT 'clear'::text
) RETURNS void
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if not public.demo_run_lease_is_current(p_run_id, p_lease_token, p_operation) then
    raise exception 'demo run % lease is stale or fenced', p_run_id
      using errcode = 'serialization_failure';
  end if;
  update public.demo_run_auth_cleanup
  set state = 'deleted', deleted_at = coalesce(deleted_at, now()), updated_at = now()
  where run_id = p_run_id and actor_key = p_actor_key
    and resolved_user_id = p_resolved_user_id;
  if not found then
    raise exception 'demo auth cleanup tombstone % is not registered', p_actor_key
      using errcode = 'foreign_key_violation';
  end if;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."register_demo_storage"(
  "p_run_id" bigint,
  "p_lease_token" text,
  "p_account_id" bigint,
  "p_bucket" text,
  "p_storage_path" text,
  "p_resource_key" text
) RETURNS void
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_run public.demo_runs;
begin
  select * into v_run
  from public.demo_runs
  where id = p_run_id
  for update;

  if not found
     or v_run.lease_token is distinct from p_lease_token
     or v_run.operation <> 'seed'
     or v_run.status <> 'seeding'
     or v_run.lease_expires_at is null
     or v_run.lease_expires_at <= now() then
    raise exception 'demo run % lease is stale or fenced', p_run_id
      using errcode = 'serialization_failure';
  end if;

  if p_bucket not in ('documents', 'entity-files', 'attachments') then
    raise exception 'invalid demo storage bucket %', p_bucket
      using errcode = 'check_violation';
  end if;
  if p_resource_key not in ('resume', 'photo', 'entity-file', 'inbox-attachment') then
    raise exception 'invalid demo storage resource %', p_resource_key
      using errcode = 'check_violation';
  end if;
  if p_storage_path is null
     or p_storage_path not like p_account_id::text || '/%'
     or p_storage_path ~ '(^|/)\.\.(/|$)' then
    raise exception 'demo storage path is outside manifest account %', p_account_id
      using errcode = 'check_violation';
  end if;
  if not exists (
    select 1
    from public.demo_run_accounts
    where run_id = p_run_id and account_id = p_account_id
  ) then
    raise exception 'demo storage account % is not in run %', p_account_id, p_run_id
      using errcode = 'foreign_key_violation';
  end if;

  insert into public.demo_run_storage (run_id, bucket, storage_path, resource_key)
  values (p_run_id, p_bucket, p_storage_path, p_resource_key)
  on conflict (bucket, storage_path) do nothing;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."restore_demo_member_state"(
  "p_run_id" bigint,
  "p_lease_token" text,
  "p_operation" text DEFAULT 'clear'::text
) RETURNS void
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_run public.demo_runs;
begin
  select * into v_run
  from public.demo_runs
  where id = p_run_id
  for update;

  if not found
     or p_operation not in ('seed', 'clear')
     or v_run.lease_token is distinct from p_lease_token
     or v_run.operation is distinct from p_operation
     or (p_operation = 'seed' and v_run.status <> 'seeding')
     or (p_operation = 'clear' and v_run.status <> 'clearing')
     or v_run.lease_expires_at is null
     or v_run.lease_expires_at <= now() then
    raise exception 'demo run % lease is stale or fenced', p_run_id
      using errcode = 'serialization_failure';
  end if;

  insert into public.member_state (user_id, active_account_id, updated_at)
  select s.user_id,
         case
           when s.original_active_account_id is null then null
           when exists (
             select 1 from public.account_members am
             where am.user_id = s.user_id
               and am.account_id = s.original_active_account_id
               and am.status = 'active'
           ) then s.original_active_account_id
           else null
         end,
         coalesce(original_updated_at, now())
  from public.demo_run_member_state s
  where s.run_id = p_run_id
  on conflict (user_id) do update
    set active_account_id = excluded.active_account_id,
        updated_at = excluded.updated_at;
end;
$$;

-- Service-owned activation/clear inventory.  It requires the exact official
-- three-context graph and the baseline scenario receipts, while allowing
-- additional registered runtime rows after activation.
CREATE OR REPLACE FUNCTION public.assert_official_demo_inventory(p_run_id bigint, p_require_active boolean DEFAULT false)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_status text; v_operation text; v_cleanup_started_at timestamptz; v_root bigint; v_resource record;
begin
  select status, operation, cleanup_started_at, root_account_id into v_status, v_operation, v_cleanup_started_at, v_root from public.demo_runs where id = p_run_id;
  if not found or (p_require_active and (v_status not in ('active','clearing') or (v_status = 'clearing' and (v_operation <> 'clear' or v_cleanup_started_at is null)))) or (not p_require_active and v_status <> 'seeding') then raise exception 'official demo run % is not in the expected inventory phase', p_run_id using errcode = 'check_violation'; end if;
  -- The context graph a run must have depends on WHEN it is asked. Before activation the seed is being held to today's contract: exactly one household, because the demo is one family. On the clear path (p_require_active) the question is different -- this run already exists, it may have been seeded before the demo became single tenant, and it is open in somebody's browser. Refusing it there does not prevent anything; it just means a real customer can never end their demo. So clear requires the root and forbids surprises, but tolerates the companions a legacy run legitimately has. Measured, not theorised: run 21 on production was seeded under the old contract and this assertion is what stopped it clearing.
  if not exists (select 1 from public.demo_run_accounts where run_id = p_run_id and context_key = 'primary-household' and context_kind = 'household' and is_root) or (select count(*) from public.demo_run_accounts where run_id = p_run_id and is_root) <> 1 or not exists (select 1 from public.demo_run_accounts where run_id = p_run_id and account_id = v_root and is_root) or exists (select 1 from public.demo_run_accounts where run_id = p_run_id and context_key not in ('primary-household','feldman-shadchanus','gross-household')) or (not p_require_active and (select count(*) from public.demo_run_accounts where run_id = p_run_id) <> 1) or (p_require_active and (select count(*) from public.demo_run_accounts where run_id = p_run_id) > 3) then raise exception 'official demo run % has an incomplete context graph', p_run_id using errcode = 'check_violation'; end if;
  if (select count(*) from public.demo_run_actor_intents where run_id = p_run_id) <> 2 or exists (select 1 from public.demo_run_actor_intents where run_id = p_run_id and state <> 'reconciled') or (select count(*) from public.demo_run_users where run_id = p_run_id) <> 2 or not exists (select 1 from public.demo_run_users where run_id = p_run_id and actor_key = 'dovid-klein') or not exists (select 1 from public.demo_run_users where run_id = p_run_id and actor_key = 'sarah-klein') or exists (select 1 from public.demo_run_actor_intents dai where dai.run_id = p_run_id and not exists (select 1 from public.demo_run_users dru where dru.run_id = dai.run_id and dru.actor_key = dai.actor_key and dru.user_id = dai.auth_user_id)) then raise exception 'official demo run % has an incomplete synthetic actor graph', p_run_id using errcode = 'check_violation'; end if;
  if not p_require_active then
    if (select count(*) from public.demo_run_resources where run_id = p_run_id) <> 19 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'invite') <> 3 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'listing') <> 1 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'listing_withdrawal') <> 1 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'share_link') <> 1 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'task') <> 1 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'share_access_log') <> 1 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'inbox_item') <> 1 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'analytics_event') <> 3 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'task_notification') <> 1 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'trusted_sender') <> 2 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'single_preference') <> 2 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'single_note') <> 2 or exists (select 1 from public.demo_run_resources where run_id = p_run_id and resource_type = 'connection') or exists (select 1 from public.demo_run_resources where run_id = p_run_id and resource_type = 'connection_invite') or exists (select 1 from public.demo_run_resources where run_id = p_run_id and resource_type = 'child_grant') or exists (select 1 from public.demo_run_resources where run_id = p_run_id and resource_type = 'thread') or exists (select 1 from public.demo_run_resources where run_id = p_run_id and resource_type = 'message') or exists (select 1 from public.demo_run_resources where run_id = p_run_id and resource_type = 'message_notification') or (select count(*) from public.demo_run_storage where run_id = p_run_id) <> 50 or (select count(*) from public.demo_run_storage where run_id = p_run_id and bucket = 'documents') <> 47 or (select count(*) from public.demo_run_storage where run_id = p_run_id and bucket = 'entity-files') <> 3 or exists (select 1 from public.demo_run_storage where run_id = p_run_id and bucket not in ('documents','entity-files')) then raise exception 'official demo run % is missing its exact baseline inventory', p_run_id using errcode = 'check_violation'; end if;
  else
    if (select count(*) from public.demo_run_resources where run_id = p_run_id) < 19 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'invite') < 3 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'listing') < 1 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'listing_withdrawal') < 1 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'share_link') < 1 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'task') < 1 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'share_access_log') < 1 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'inbox_item') < 1 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'analytics_event') < 3 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'task_notification') < 1 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'trusted_sender') < 2 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'single_preference') < 2 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'single_note') < 2 or (select count(*) from public.demo_run_storage where run_id = p_run_id) < 50 or (select count(*) from public.demo_run_storage where run_id = p_run_id and bucket = 'documents') < 47 or (select count(*) from public.demo_run_storage where run_id = p_run_id and bucket = 'entity-files') < 3 or exists (select 1 from public.demo_run_storage where run_id = p_run_id and bucket not in ('documents','entity-files')) then raise exception 'official demo run % is missing a baseline resource or storage receipt', p_run_id using errcode = 'check_violation'; end if;
  end if;
  if not p_require_active and ((select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'task_notification') <> 1 or (select count(*) from public.demo_run_resources where run_id = p_run_id and resource_type = 'share_access_log') <> 1 or not exists (select 1 from public.singles where account_id = v_root) or (select count(*) from public.single_preferences where account_id = v_root) <> 2 or (select count(*) from public.single_notes where account_id = v_root) <> 2 or not exists (select 1 from public.shidduchim where account_id = v_root) or not exists (select 1 from public.task_notifications tn join public.demo_run_resources drr on drr.resource_type = 'task_notification' and drr.resource_id = tn.id and drr.run_id = p_run_id where tn.simulated and tn.status = 'sent') or not exists (select 1 from public.share_access_log sal join public.demo_run_resources drr on drr.resource_type = 'share_access_log' and drr.resource_id = sal.id and drr.run_id = p_run_id where sal.simulated) or exists (select 1 from public.demo_run_resources drr join public.task_notifications tn on tn.id = drr.resource_id where drr.run_id = p_run_id and drr.resource_type = 'task_notification' and (tn.simulated is not true or tn.status <> 'sent')) ) then raise exception 'official demo run % is missing a simulated outcome', p_run_id using errcode = 'check_violation'; end if;
  for v_resource in select resource_type, resource_id from public.demo_run_resources where run_id = p_run_id loop perform public.assert_demo_resource_ownership(p_run_id, v_resource.resource_type, v_resource.resource_id, not p_require_active); end loop;
end;
$function$;
CREATE OR REPLACE FUNCTION public.activate_demo_run(p_run_id bigint, p_lease_token text, p_active_root_name text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare v_run public.demo_runs;
begin
  select * into v_run from public.demo_runs where id = p_run_id for update;
  if not found or v_run.lease_token is distinct from p_lease_token or v_run.operation <> 'seed' or v_run.status <> 'seeding' or v_run.lease_expires_at is null or v_run.lease_expires_at <= clock_timestamp() then raise exception 'demo run % lease is stale or fenced', p_run_id using errcode = 'serialization_failure'; end if;
  perform public.assert_official_demo_inventory(p_run_id, false);
  update public.accounts set name = p_active_root_name, demo = true where id = v_run.root_account_id;
  update public.demo_runs set status = 'active', operation = null, lease_token = null, lease_expires_at = null, updated_at = now() where id = p_run_id;
  update public.demo_onboarding_intents set state = 'completed', demo_run_id = p_run_id, last_error = null, updated_at = now() where account_id = v_run.root_account_id;
  return jsonb_build_object('run_id', p_run_id, 'status', 'active');
end;
$function$;

CREATE OR REPLACE FUNCTION "public"."fail_demo_run"(
  "p_run_id" bigint,
  "p_lease_token" text,
  "p_operation" text
) RETURNS boolean
    LANGUAGE "sql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  update public.demo_runs
  set status = 'failed', operation = null, lease_token = null,
      lease_expires_at = null, updated_at = now()
  where id = p_run_id
    and lease_token = p_lease_token
    and operation = p_operation
    and status in ('seeding', 'clearing')
  returning true;
$$;

CREATE OR REPLACE FUNCTION "public"."fail_demo_onboarding_seed"(
  "p_run_id" bigint,
  "p_lease_token" text,
  "p_error" text DEFAULT NULL::text
) RETURNS void
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_root_account_id bigint;
begin
  select root_account_id into v_root_account_id
  from public.demo_runs
  where id = p_run_id;
  if not found or not public.demo_run_lease_is_current(p_run_id, p_lease_token, 'seed') then
    return;
  end if;
  update public.demo_onboarding_intents
  set state = 'failed', demo_run_id = p_run_id,
      last_error = left(coalesce(p_error, 'demo seed failed'), 500),
      updated_at = now()
  where account_id = v_root_account_id and state <> 'completed';
end;
$$;

CREATE OR REPLACE FUNCTION "public"."delete_demo_companion_contexts"(
  "p_run_id" bigint,
  "p_lease_token" text,
  "p_operation" text DEFAULT 'seed'::text
) RETURNS void
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_run public.demo_runs;
  v_companion_account_id bigint;
begin
  select * into v_run from public.demo_runs where id = p_run_id for update;
  if not found or p_operation not in ('seed', 'clear')
     or v_run.lease_token is distinct from p_lease_token
     or v_run.operation is distinct from p_operation
     or (p_operation = 'seed' and v_run.status <> 'seeding')
     or (p_operation = 'clear' and v_run.status <> 'clearing')
     or v_run.lease_expires_at is null or v_run.lease_expires_at <= now() then
    raise exception 'demo run % lease is stale or fenced', p_run_id
      using errcode = 'serialization_failure';
  end if;

  for v_companion_account_id in
    select dra.account_id from public.demo_run_accounts dra
    where dra.run_id = p_run_id and not dra.is_root
  loop
    if not public.account_storage_cleanup_fence(v_companion_account_id) then
      raise exception 'demo companion account % has pending Storage cleanup', v_companion_account_id
        using errcode = 'check_violation';
    end if;
  end loop;

  delete from public.account_members am
  where am.account_id in (
    select dra.account_id from public.demo_run_accounts dra
    where dra.run_id = p_run_id and not dra.is_root
  );
  delete from public.accounts a
  where a.id in (
    select dra.account_id from public.demo_run_accounts dra
    where dra.run_id = p_run_id and not dra.is_root
  );
end;
$$;

-- The final seed compensation delete must remain lease-fenced in SQL.  The
-- preceding cleanup RPC commits before this one, so a direct client delete
-- would let a clear/reseed claim the run between those two transactions.
CREATE OR REPLACE FUNCTION public.finalize_demo_seed_cleanup(p_run_id bigint, p_lease_token text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_run public.demo_runs;
  v_accounts bigint[];
  v_deleted boolean;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'demo seed finalization requires the seed service role'
      using errcode = 'insufficient_privilege';
  end if;
  select array_agg(account_id order by account_id) into v_accounts
  from public.demo_run_accounts where run_id = p_run_id;
  perform public.demo_lock_account_axes(v_accounts, 'update');
  select * into strict v_run from public.demo_runs where id = p_run_id for update;
  if v_run.lease_token is distinct from p_lease_token
     or v_run.operation is distinct from 'seed'
     or v_run.status is distinct from 'seeding'
     or v_run.lease_expires_at is null
     or v_run.lease_expires_at <= clock_timestamp() then
    raise exception 'demo run % lease is stale or fenced', p_run_id
      using errcode = 'serialization_failure';
  end if;
  delete from public.demo_runs
  where id = p_run_id and lease_token = p_lease_token
    and operation = 'seed' and status = 'seeding'
  returning true into v_deleted;
  if not found then
    raise exception 'demo run % lease is stale or fenced', p_run_id
      using errcode = 'serialization_failure';
  end if;
  return true;
exception when no_data_found then
  raise exception 'demo run % lease is stale or fenced', p_run_id
    using errcode = 'serialization_failure';
end;
$function$;

CREATE OR REPLACE FUNCTION "public"."finalize_demo_clear"(
  "p_run_id" bigint,
  "p_lease_token" text,
  "p_release_demo" boolean DEFAULT false,
  "p_release_persona" boolean DEFAULT false,
  "p_actor_user_id" uuid DEFAULT NULL::uuid
) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_run public.demo_runs;
  v_active_members integer;
  v_completed_at timestamp with time zone := now();
  v_archived_membership_id bigint;
  v_companion_account_id bigint;
begin
  select * into v_run from public.demo_runs where id = p_run_id for update;
  if not found or v_run.status <> 'clearing'
     or v_run.operation <> 'clear'
     or v_run.lease_token is distinct from p_lease_token
     or v_run.lease_expires_at is null
     or v_run.lease_expires_at <= now() then
    raise exception 'demo run % clear lease is stale or fenced', p_run_id
      using errcode = 'serialization_failure';
  end if;

  if p_release_persona and p_actor_user_id is not null then
    select count(*) into v_active_members
    from public.account_members
    where account_id = v_run.root_account_id and status = 'active';
    if v_active_members = 1 then
      update public.account_members
      set status = 'archived'
      where account_id = v_run.root_account_id
        and user_id = p_actor_user_id
        and role = 'parent_admin'
        and status = 'active'
      returning id into v_archived_membership_id;
    end if;
  end if;

  if exists (
    select 1
    from public.demo_run_users dru
    where dru.run_id = p_run_id
      and not exists (
        select 1 from public.demo_run_auth_cleanup dac
        where dac.run_id = dru.run_id
          and dac.actor_key = dru.actor_key
          and dac.resolved_user_id = dru.user_id
          and dac.state = 'deleted'
      )
  ) then
    raise exception 'demo clear cannot finalize before every exact Auth actor is deleted'
      using errcode = 'check_violation';
  end if;

  -- Companion accounts stay present until this transaction. That keeps a
  -- failed clear's manifest strictly valid after every external/Auth step and
  -- makes account removal atomic with finalization.
  for v_companion_account_id in
    select dra.account_id from public.demo_run_accounts dra
    where dra.run_id = p_run_id and not dra.is_root
  loop
    if not public.account_storage_cleanup_fence(v_companion_account_id) then
      raise exception 'demo companion account % has pending Storage cleanup', v_companion_account_id
        using errcode = 'check_violation';
    end if;
  end loop;

  delete from public.account_members am
  where am.account_id in (
    select dra.account_id
    from public.demo_run_accounts dra
    where dra.run_id = p_run_id and not dra.is_root
  );
  delete from public.accounts a
  where a.id in (
    select dra.account_id
    from public.demo_run_accounts dra
    where dra.run_id = p_run_id and not dra.is_root
  );

  -- Restore only a live membership. In particular, when release_persona
  -- archived the sole bootstrap membership above, active_account_id becomes
  -- NULL rather than pointing at that archived row.
  insert into public.member_state (user_id, active_account_id, updated_at)
  select s.user_id,
         case
           when s.original_active_account_id is null then null
           when exists (
             select 1 from public.account_members am
             where am.user_id = s.user_id
               and am.account_id = s.original_active_account_id
               and am.status = 'active'
           ) then s.original_active_account_id
           else null
         end,
         coalesce(s.original_updated_at, now())
  from public.demo_run_member_state s
  where s.run_id = p_run_id
  on conflict (user_id) do update
    set active_account_id = excluded.active_account_id,
        updated_at = excluded.updated_at;

  update public.accounts
  set name = coalesce(v_run.original_root_name, name),
      demo = case when p_release_demo then false else demo end
  where id = v_run.root_account_id;

  if (p_release_persona or p_release_demo) and p_actor_user_id is not null then
    delete from public.demo_onboarding_intents
    where user_id = p_actor_user_id
      and account_id = v_run.root_account_id;
  end if;

  if p_release_demo and p_actor_user_id is not null then
    insert into public.demo_clear_receipts
      (user_id, root_account_id, completed_at, release_demo)
    values (p_actor_user_id, v_run.root_account_id, v_completed_at, true)
    on conflict (user_id, root_account_id) do update
      set completed_at = excluded.completed_at,
          release_demo = excluded.release_demo;
  end if;

  delete from public.demo_runs where id = p_run_id;

  -- The demo is over: the root household must not survive it.
  --
  -- This function used to archive the caller's sole bootstrap membership,
  -- flip `demo = false` and KEEP the account. Because my_contexts() and
  -- current_context_id() both require an ACTIVE membership, that account was
  -- unreachable to everyone the instant this transaction committed -- and a
  -- fresh one was built on the next demo, so every clear -> demo cycle
  -- stranded one more empty household in the database forever. The hosted
  -- acceptance harness was quietly sweeping them, which is exactly why it
  -- stayed invisible.
  --
  -- Deliberately AFTER `delete from public.demo_runs`: the run row and its
  -- cascading manifest are themselves disposability blockers, so the account
  -- only becomes deletable once this clear has finished owning it.
  --
  -- Only on the release path. `admin_reseed_demo_accounts` clears with
  -- p_release_demo = false because it is about to seed the SAME root again.
  if p_release_demo and p_actor_user_id is not null then
    if not public.dispose_orphaned_account(v_run.root_account_id)
       and v_archived_membership_id is not null then
      -- Something the clear did not remove is still holding the account.
      -- Give it back to the caller rather than strand it: an account that
      -- cannot be deleted must stay reachable. Never both, never neither --
      -- assert_account_not_orphaned() enforces exactly that at commit.
      update public.account_members
      set status = 'active'
      where id = v_archived_membership_id;
    end if;
  end if;

  return jsonb_build_object(
    'outcome', 'finalized',
    'run_id', p_run_id,
    'completed_at', v_completed_at
  );
end;
$$;

-- Final official demo audit repairs; kept at the end so schema replay uses
-- the same definitions as the final migration.
CREATE OR REPLACE FUNCTION "public"."demo_lock_account_axes"("p_accounts" bigint[], "p_lock_mode" "text") RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account_id bigint;
begin
  if p_lock_mode not in ('key share', 'update') then
    raise exception 'invalid demo account lock mode %', p_lock_mode
      using errcode = 'invalid_parameter_value';
  end if;

  -- Every caller uses this same ordered lock acquisition.  Never replace
  -- this with a single unordered ANY() lock: two multi-account rows could
  -- otherwise deadlock while a seed/clear operation is in flight.
  for v_account_id in
    select distinct account_id
    from unnest(coalesce(p_accounts, array[]::bigint[])) as requested(account_id)
    where account_id is not null
    order by account_id
  loop
    execute format(
      'select id from public.accounts where id = $1 for %s',
      p_lock_mode
    ) using v_account_id;
  end loop;
end;
$$;

CREATE OR REPLACE FUNCTION public.assert_demo_resource_ownership(p_run_id bigint, p_resource_type text, p_resource_id bigint, p_require_present boolean DEFAULT true)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_row jsonb;
  v_parent jsonb;
  v_single_account bigint;
  v_account_id bigint;
  v_connection_id bigint;
  v_parent_account_id bigint;
  v_parent_connection_id bigint;
  v_accounts bigint[] := array[]::bigint[];
  v_table_name text;
begin
  if p_resource_id is null or p_resource_id <= 0 then
    raise exception 'demo resource id must be positive'
      using errcode = 'check_violation';
  end if;

  v_table_name := case p_resource_type
    when 'invite' then 'invites'
    when 'connection_invite' then 'connection_invites'
    when 'child_grant' then 'child_grants'
    when 'connection' then 'connections'
    when 'thread' then 'threads'
    when 'message' then 'messages'
    when 'listing' then 'listings'
    when 'share_link' then 'share_links'
    when 'task' then 'tasks'
    when 'share_access_log' then 'share_access_log'
    when 'inbox_item' then 'inbox_items'
    when 'analytics_event' then 'analytics_events'
    when 'message_notification' then 'message_notifications'
    when 'task_notification' then 'task_notifications'
    when 'trusted_sender' then 'trusted_senders'
    when 'single_preference' then 'single_preferences'
    when 'single_note' then 'single_notes'
    else null
  end;
  if p_resource_type = 'listing_withdrawal' then
    select to_jsonb(row) into v_row
    from (
      select * from public.listing_withdrawal_locks
      where single_id = p_resource_id
    ) row;
  elsif v_table_name is null then
    raise exception 'invalid demo resource type %', p_resource_type
      using errcode = 'check_violation';
  else
    execute format(
      'select to_jsonb(row) from (select * from public.%I where id = $1) row',
      v_table_name
    ) into v_row using p_resource_id;
  end if;
  if v_row is null then
    if p_require_present then
      raise exception 'demo resource %/% does not exist', p_resource_type, p_resource_id
        using errcode = 'foreign_key_violation';
    end if;
    return;
  end if;

  if p_resource_type = 'connection' then
    v_accounts := array[
      nullif(v_row->>'household_account_id', '')::bigint,
      nullif(v_row->>'shadchanus_account_id', '')::bigint
    ];
  elsif p_resource_type = 'connection_invite' then
    v_account_id := nullif(v_row->>'inviter_account_id', '')::bigint;
    if v_account_id is null then
      raise exception 'demo connection invite % has no inviter owner', p_resource_id
        using errcode = 'foreign_key_violation';
    end if;
    v_accounts := array[v_account_id];
    if nullif(v_row->>'accepted_by_account_id', '') is not null then
      v_accounts := array_append(v_accounts, (v_row->>'accepted_by_account_id')::bigint);
    elsif v_row->>'status' = 'accepted' then
      raise exception 'demo accepted connection invite % has no accepting endpoint', p_resource_id
        using errcode = 'check_violation';
    end if;
  elsif p_resource_type = 'child_grant' then
    v_account_id := nullif(v_row->>'proposer_account_id', '')::bigint;
    if v_account_id is null then
      raise exception 'demo child grant % has no proposer owner', p_resource_id
        using errcode = 'foreign_key_violation';
    end if;
    v_accounts := array[v_account_id];
    select account_id into v_single_account
    from public.singles
    where id = (v_row->>'target_single_id')::bigint;
    if v_single_account is null then
      raise exception 'demo child grant % has no owned target single', p_resource_id
        using errcode = 'foreign_key_violation';
    end if;
    v_accounts := array_append(v_accounts, v_single_account);
    if nullif(v_row->>'grantee_account_id', '') is not null then
      v_accounts := array_append(v_accounts, (v_row->>'grantee_account_id')::bigint);
    elsif v_row->>'status' = 'accepted' then
      raise exception 'demo accepted child grant % has no grantee endpoint', p_resource_id
        using errcode = 'check_violation';
    end if;
    if nullif(v_row->>'severed_by_account_id', '') is not null then
      v_accounts := array_append(v_accounts, (v_row->>'severed_by_account_id')::bigint);
    end if;
  elsif p_resource_type in ('thread', 'message') then
    v_account_id := nullif(v_row->>'account_id', '')::bigint;
    v_connection_id := nullif(v_row->>'connection_id', '')::bigint;
    if p_resource_type = 'thread' then
      if (v_account_id is null) = (v_connection_id is null) then
        raise exception 'demo thread % must have exactly one ownership axis', p_resource_id
          using errcode = 'check_violation';
      end if;
      if v_connection_id is not null then
        select household_account_id, shadchanus_account_id
          into v_parent_account_id, v_single_account
        from public.connections where id = v_connection_id;
        if v_parent_account_id is null or v_single_account is null then
          raise exception 'demo thread % has a missing connection owner', p_resource_id
            using errcode = 'foreign_key_violation';
        end if;
        v_accounts := array[v_parent_account_id, v_single_account];
        if exists (
          select 1 from public.thread_participants tp
          where tp.thread_id = p_resource_id
            and tp.connection_id is distinct from v_connection_id
        ) then
          raise exception 'demo thread % has an inconsistent participant axis', p_resource_id
            using errcode = 'check_violation';
        end if;
      else
        v_accounts := array[v_account_id];
        if exists (
          select 1 from public.thread_participants tp
          where tp.thread_id = p_resource_id
            and (tp.connection_id is not null or tp.account_id is distinct from v_account_id)
        ) then
          raise exception 'demo thread % has an inconsistent account owner', p_resource_id
            using errcode = 'check_violation';
        end if;
      end if;
    else
      select to_jsonb(row) into v_parent
      from (select * from public.threads where id = (v_row->>'thread_id')::bigint) row;
      if v_parent is null then
        raise exception 'demo message % has no owned parent thread', p_resource_id
          using errcode = 'foreign_key_violation';
      end if;
      v_parent_account_id := nullif(v_parent->>'account_id', '')::bigint;
      v_parent_connection_id := nullif(v_parent->>'connection_id', '')::bigint;
      if v_account_id is distinct from v_parent_account_id
         or v_connection_id is distinct from v_parent_connection_id then
        raise exception 'demo message % crosses its parent thread axis', p_resource_id
          using errcode = 'check_violation';
      end if;
      if v_connection_id is not null then
        select household_account_id, shadchanus_account_id
          into v_parent_account_id, v_single_account
        from public.connections where id = v_connection_id;
        v_accounts := array[v_parent_account_id, v_single_account];
      else
        v_accounts := array[v_account_id];
      end if;
    end if;
  elsif p_resource_type = 'message_notification' then
    v_accounts := array[nullif(v_row->>'account_id', '')::bigint];
    v_connection_id := nullif(v_row->>'connection_id', '')::bigint;
    if v_connection_id is not null then
      select household_account_id, shadchanus_account_id
        into v_parent_account_id, v_single_account
      from public.connections where id = v_connection_id;
      v_accounts := array[v_parent_account_id, v_single_account];
    end if;
    select to_jsonb(row) into v_parent
    from (select * from public.messages where id = (v_row->>'message_id')::bigint) row;
    if v_parent is null
       or v_connection_id is distinct from nullif(v_parent->>'connection_id', '')::bigint then
      raise exception 'demo message notification % has an inconsistent message owner', p_resource_id
        using errcode = 'check_violation';
    end if;
  elsif p_resource_type = 'task_notification' then
    select account_id into v_account_id from public.tasks where id = (v_row->>'task_id')::bigint;
    v_accounts := array[v_account_id];
  elsif p_resource_type = 'share_access_log' then
    select account_id into v_account_id from public.share_links where id = (v_row->>'share_link_id')::bigint;
    v_accounts := array[v_account_id];
  elsif p_resource_type in ('invite', 'listing', 'listing_withdrawal', 'share_link', 'task',
                            'inbox_item', 'analytics_event', 'trusted_sender',
                            'single_preference', 'single_note') then
    v_account_id := nullif(v_row->>'account_id', '')::bigint;
    v_accounts := array[v_account_id];
    if p_resource_type in ('single_preference', 'single_note') then
      select account_id into v_single_account from public.singles
      where id = (v_row->>'single_id')::bigint;
      if v_single_account is distinct from v_account_id then
        raise exception 'demo private single content %/% crosses its single owner', p_resource_type, p_resource_id
          using errcode = 'check_violation';
      end if;
    end if;
  end if;

  v_accounts := array_remove(v_accounts, null);
  if exists (
    select 1 from unnest(v_accounts) requested(account_id)
    where requested.account_id is null
       or not exists (
         select 1 from public.demo_run_accounts dra
         where dra.run_id = p_run_id and dra.account_id = requested.account_id
       )
  ) then
    raise exception 'demo resource %/% is not owned by run %', p_resource_type, p_resource_id, p_run_id
      using errcode = 'foreign_key_violation';
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION "public"."enforce_demo_write_barrier"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_row jsonb;
  v_accounts bigint[] := array[]::bigint[];
  v_run_id bigint;
  v_status text;
  v_target_single_id bigint;
begin
  if auth.uid() is null and not public.demo_seed_request_marked() then
    if tg_op = 'DELETE' then return old; else return new; end if;
  end if;

  -- UPDATE contributes both axes.  Locking only NEW lets a move from one
  -- account/connection to another evade the lifecycle fence.
  if tg_op <> 'INSERT' then
    v_row := to_jsonb(old);
    if v_row ? 'account_id' then
      v_accounts := array_append(v_accounts, nullif(v_row->>'account_id', '')::bigint);
    end if;
    if tg_table_name = 'connections' then
      v_accounts := v_accounts || array[
        (v_row->>'household_account_id')::bigint,
        (v_row->>'shadchanus_account_id')::bigint
      ];
    elsif tg_table_name = 'connection_invites' then
      v_accounts := array_append(
        v_accounts, nullif(v_row->>'inviter_account_id', '')::bigint
      );
      if v_row->>'status' = 'accepted'
         and nullif(v_row->>'accepted_by_account_id', '') is null then
        raise exception 'demo accepted connection invite has no accepting endpoint'
          using errcode = 'check_violation';
      end if;
      if nullif(v_row->>'accepted_by_account_id', '') is not null then
        v_accounts := array_append(
          v_accounts, (v_row->>'accepted_by_account_id')::bigint
        );
      end if;
    elsif tg_table_name = 'child_grants' then
      v_accounts := array_append(
        v_accounts, nullif(v_row->>'proposer_account_id', '')::bigint
      );
      if v_row->>'status' = 'accepted'
         and nullif(v_row->>'grantee_account_id', '') is null then
        raise exception 'demo accepted child grant has no grantee endpoint'
          using errcode = 'check_violation';
      end if;
      if nullif(v_row->>'grantee_account_id', '') is not null then
        v_accounts := array_append(
          v_accounts, (v_row->>'grantee_account_id')::bigint
        );
      end if;
      v_target_single_id := nullif(v_row->>'target_single_id', '')::bigint;
      if v_target_single_id is null
         or not exists (
           select 1 from public.singles s
           where s.id = v_target_single_id and s.account_id is not null
         ) then
        raise exception 'demo child grant has no owned target single'
          using errcode = 'foreign_key_violation';
      end if;
      v_accounts := array_append(
        v_accounts,
        (select s.account_id from public.singles s where s.id = v_target_single_id)
      );
      if nullif(v_row->>'severed_by_account_id', '') is not null then
        v_accounts := array_append(
          v_accounts, (v_row->>'severed_by_account_id')::bigint
        );
      end if;
    elsif tg_table_name in ('threads', 'thread_participants', 'messages', 'message_notifications')
          and nullif(v_row->>'connection_id', '') is not null then
      v_accounts := v_accounts || array(
        select x.account_id from (
          select c.household_account_id account_id from public.connections c where c.id = (v_row->>'connection_id')::bigint
          union all
          select c.shadchanus_account_id from public.connections c where c.id = (v_row->>'connection_id')::bigint
        ) x where x.account_id is not null
      );
    elsif tg_table_name = 'share_access_log' then
      v_accounts := v_accounts || array(
        select sl.account_id from public.share_links sl
        where sl.id = nullif(v_row->>'share_link_id', '')::bigint
      );
    end if;
  end if;
  if tg_op <> 'DELETE' then
    v_row := to_jsonb(new);
    if v_row ? 'account_id' then
      v_accounts := array_append(v_accounts, nullif(v_row->>'account_id', '')::bigint);
    end if;
    if tg_table_name = 'connections' then
      v_accounts := v_accounts || array[
        (v_row->>'household_account_id')::bigint,
        (v_row->>'shadchanus_account_id')::bigint
      ];
    elsif tg_table_name = 'connection_invites' then
      v_accounts := array_append(
        v_accounts, nullif(v_row->>'inviter_account_id', '')::bigint
      );
      if v_row->>'status' = 'accepted'
         and nullif(v_row->>'accepted_by_account_id', '') is null then
        raise exception 'demo accepted connection invite has no accepting endpoint'
          using errcode = 'check_violation';
      end if;
      if nullif(v_row->>'accepted_by_account_id', '') is not null then
        v_accounts := array_append(
          v_accounts, (v_row->>'accepted_by_account_id')::bigint
        );
      end if;
    elsif tg_table_name = 'child_grants' then
      v_accounts := array_append(
        v_accounts, nullif(v_row->>'proposer_account_id', '')::bigint
      );
      if v_row->>'status' = 'accepted'
         and nullif(v_row->>'grantee_account_id', '') is null then
        raise exception 'demo accepted child grant has no grantee endpoint'
          using errcode = 'check_violation';
      end if;
      if nullif(v_row->>'grantee_account_id', '') is not null then
        v_accounts := array_append(
          v_accounts, (v_row->>'grantee_account_id')::bigint
        );
      end if;
      v_target_single_id := nullif(v_row->>'target_single_id', '')::bigint;
      if v_target_single_id is null
         or not exists (
           select 1 from public.singles s
           where s.id = v_target_single_id and s.account_id is not null
         ) then
        raise exception 'demo child grant has no owned target single'
          using errcode = 'foreign_key_violation';
      end if;
      v_accounts := array_append(v_accounts, (select s.account_id from public.singles s where s.id = v_target_single_id));
    elsif tg_table_name in ('threads', 'thread_participants', 'messages', 'message_notifications')
          and nullif(v_row->>'connection_id', '') is not null then
      v_accounts := v_accounts || array(
        select x.account_id from (
          select c.household_account_id account_id from public.connections c where c.id = (v_row->>'connection_id')::bigint
          union all
          select c.shadchanus_account_id from public.connections c where c.id = (v_row->>'connection_id')::bigint
        ) x where x.account_id is not null
      );
    elsif tg_table_name = 'share_access_log' then
      v_accounts := v_accounts || array(
        select sl.account_id from public.share_links sl
        where sl.id = nullif(v_row->>'share_link_id', '')::bigint
      );
    end if;
  end if;

  -- Nullable relationship endpoints are optional history axes, not NULL
  -- account owners. Required axes and accepted-state endpoints are checked
  -- above; removing NULLs keeps pending/revoked rows seedable while every
  -- present endpoint still participates in the same-run check below.
  if tg_table_name = 'connection_invites' then
    if nullif(v_row->>'inviter_account_id', '') is null then
      raise exception 'demo connection invite has no inviter owner'
        using errcode = 'foreign_key_violation';
    end if;
    if v_row->>'status' = 'accepted'
       and nullif(v_row->>'accepted_by_account_id', '') is null then
      raise exception 'demo accepted connection invite has no accepting endpoint'
        using errcode = 'check_violation';
    end if;
  elsif tg_table_name = 'child_grants' then
    if nullif(v_row->>'proposer_account_id', '') is null
       or nullif(v_row->>'target_single_id', '') is null
       or not exists (
         select 1 from public.singles s
         where s.id = nullif(v_row->>'target_single_id', '')::bigint
           and s.account_id is not null
       ) then
      raise exception 'demo child grant has no owned target single'
        using errcode = 'foreign_key_violation';
    end if;
    if v_row->>'status' = 'accepted'
       and nullif(v_row->>'grantee_account_id', '') is null then
      raise exception 'demo accepted child grant has no grantee endpoint'
        using errcode = 'check_violation';
    end if;
  end if;
  v_accounts := array_remove(v_accounts, null);

  -- The lifecycle path takes FOR UPDATE; customer writes take FOR KEY SHARE.
  -- This is the single ordering boundary for seed-start and active-clear.
  perform public.demo_lock_account_axes(v_accounts, 'key share');

  select dr.id, dr.status into v_run_id, v_status
  from public.demo_runs dr
  join public.demo_run_accounts dra on dra.run_id = dr.id
  where dr.status in ('seeding', 'active', 'clearing', 'failed')
    and dra.account_id = any(v_accounts)
  order by dr.id desc
  limit 1
  for share of dr;
  if v_run_id is null then
    if tg_op = 'DELETE' then return old; else return new; end if;
  end if;

  if exists (
    select 1 from unnest(v_accounts) requested(account_id)
    where requested.account_id is not null
      and not exists (
        select 1 from public.demo_run_accounts dra
        where dra.run_id = v_run_id and dra.account_id = requested.account_id
      )
  ) then
    raise exception 'demo boundary violation: customer write crosses the demo bundle'
      using errcode = 'check_violation';
  end if;
  if v_status = 'seeding' and auth.uid() is null and coalesce((
    select bool_and(public.demo_seed_service_authorized(requested.account_id))
    from unnest(v_accounts) requested(account_id)
    where requested.account_id is not null
  ), false) then
    if tg_op = 'DELETE' then return old; else return new; end if;
  end if;
  if v_status = 'seeding' and exists (
    select 1 from public.demo_run_users dru
    where dru.run_id = v_run_id and dru.user_id = auth.uid()
  ) then
    if tg_op = 'DELETE' then return old; else return new; end if;
  end if;
  if v_status = 'active' then
    if tg_op = 'DELETE' then return old; else return new; end if;
  end if;
  raise exception 'demo lifecycle is busy; customer writes are temporarily blocked'
    using errcode = 'lock_not_available';
end;
$$;

CREATE OR REPLACE FUNCTION "public"."begin_demo_seed"("p_root_account_id" bigint, "p_lease_token" "text" DEFAULT NULL::"text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_account public.accounts;
  v_run public.demo_runs;
  v_token text;
begin
  perform public.demo_lock_account_axes(array[p_root_account_id], 'update');
  perform public.wait_for_demo_ingest_account_claims(p_root_account_id, 30);
  select * into v_account from public.accounts where id = p_root_account_id;
  if not found then
    raise exception 'demo root account % not found', p_root_account_id
      using errcode = 'foreign_key_violation';
  end if;
  perform public.demo_assert_empty_account(p_root_account_id);
  if exists (
    select 1 from public.demo_runs
    where root_account_id = p_root_account_id
      and status in ('seeding', 'active', 'clearing', 'failed')
  ) then
    raise exception 'demo run already exists for root account %', p_root_account_id
      using errcode = 'unique_violation';
  end if;
  v_token := coalesce(nullif(p_lease_token, ''), gen_random_uuid()::text);
  insert into public.demo_runs (
    root_account_id, status, lease_token, lease_epoch, operation,
    lease_expires_at, original_root_name
  ) values (
    p_root_account_id, 'seeding', v_token, 1, 'seed',
    now() + interval '15 minutes', v_account.name
  ) returning * into v_run;
  insert into public.demo_run_accounts (
    run_id, account_id, context_key, context_kind, is_root
  ) values (
    v_run.id, p_root_account_id, 'primary-household', 'household', true
  );
  insert into public.demo_run_member_state (
    run_id, user_id, original_active_account_id, original_updated_at
  )
  select distinct on (am.user_id)
    v_run.id, am.user_id, ms.active_account_id, ms.updated_at
  from public.account_members am
  left join public.member_state ms on ms.user_id = am.user_id
  where am.account_id = p_root_account_id
    and am.status = 'active'
    and am.user_id is not null
  order by am.user_id, am.id;
  return jsonb_build_object(
    'run_id', v_run.id, 'lease_token', v_token,
    'lease_epoch', v_run.lease_epoch, 'original_root_name', v_account.name
  );
end;
$$;

CREATE OR REPLACE FUNCTION "public"."claim_demo_clear"("p_root_account_id" bigint, "p_lease_token" "text" DEFAULT NULL::"text") RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_run public.demo_runs;
  v_run_id bigint;
  v_accounts bigint[];
  v_token text;
begin
  -- Resolve first, then lock every account axis before locking the run.  This
  -- is the same order used by begin_demo_seed and the write barrier.
  select id into v_run_id
  from public.demo_runs
  where root_account_id = p_root_account_id
    and status in ('seeding', 'active', 'clearing', 'failed')
  order by id desc limit 1;
  if v_run_id is null then
    return jsonb_build_object('outcome', 'no_run');
  end if;
  select array_agg(account_id order by account_id) into v_accounts
  from public.demo_run_accounts where run_id = v_run_id;
  perform public.demo_lock_account_axes(v_accounts, 'update');
  select * into v_run from public.demo_runs where id = v_run_id for update;
  if not found or v_run.root_account_id <> p_root_account_id
     or v_run.status not in ('seeding', 'active', 'clearing', 'failed') then
    return jsonb_build_object('outcome', 'no_run');
  end if;
  if v_run.status in ('seeding', 'clearing')
     and v_run.lease_expires_at > now() then
    raise exception 'demo run % is busy', v_run.id
      using errcode = 'lock_not_available';
  end if;
  v_token := coalesce(nullif(p_lease_token, ''), gen_random_uuid()::text);
  update public.demo_runs
  set status = 'clearing', operation = 'clear', lease_token = v_token,
      lease_epoch = lease_epoch + 1,
      lease_expires_at = now() + interval '15 minutes',
      cleanup_started_at = coalesce(cleanup_started_at, now()), updated_at = now()
  where id = v_run.id returning * into v_run;
  return jsonb_build_object(
    'outcome', 'claimed', 'run_id', v_run.id, 'lease_token', v_token,
    'lease_epoch', v_run.lease_epoch, 'root_account_id', v_run.root_account_id,
    'original_root_name', v_run.original_root_name, 'status', v_run.status
  );
end;
$$;

CREATE OR REPLACE FUNCTION "public"."register_demo_resource"("p_run_id" bigint, "p_lease_token" "text", "p_resource_type" "text", "p_resource_id" bigint) RETURNS "void"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if not public.demo_run_lease_is_current(p_run_id, p_lease_token, 'seed') then
    raise exception 'demo run % lease is stale or fenced', p_run_id
      using errcode = 'serialization_failure';
  end if;
  perform public.assert_demo_resource_ownership(p_run_id, p_resource_type, p_resource_id, true);
  insert into public.demo_run_resources (run_id, resource_type, resource_id)
  values (p_run_id, p_resource_type, p_resource_id)
  on conflict (run_id, resource_type, resource_id) do nothing;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."seed_demo_single_private_content"("p_run_id" bigint, "p_lease_token" "text", "p_account_id" bigint, "p_single_id" bigint, "p_preference_body" "text", "p_preference_visible_to_manager" boolean, "p_note_body" "text", "p_note_visible_to_manager" boolean) RETURNS "jsonb"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_preference_id bigint;
  v_note_id bigint;
begin
  if not public.demo_run_lease_is_current(p_run_id, p_lease_token, 'seed')
     or not exists (
       select 1 from public.demo_run_accounts dra
       join public.demo_runs dr on dr.id = dra.run_id
       where dra.run_id = p_run_id and dra.account_id = p_account_id
         and dra.is_root and dr.status = 'seeding'
     ) then
    raise exception 'demo private content seed is stale or outside the root run'
      using errcode = 'serialization_failure';
  end if;
  if not exists (
    select 1 from public.singles s
    where s.id = p_single_id and s.account_id = p_account_id
  ) then
    raise exception 'demo private content single % is not owned by account %', p_single_id, p_account_id
      using errcode = 'foreign_key_violation';
  end if;
  insert into public.single_preferences (account_id, single_id, body, visible_to_manager)
  values (p_account_id, p_single_id, p_preference_body, p_preference_visible_to_manager)
  returning id into v_preference_id;
  insert into public.single_notes (account_id, single_id, body, visible_to_manager)
  values (p_account_id, p_single_id, p_note_body, p_note_visible_to_manager)
  returning id into v_note_id;
  perform public.assert_demo_resource_ownership(p_run_id, 'single_preference', v_preference_id, true);
  perform public.assert_demo_resource_ownership(p_run_id, 'single_note', v_note_id, true);
  insert into public.demo_run_resources (run_id, resource_type, resource_id)
  values (p_run_id, 'single_preference', v_preference_id),
         (p_run_id, 'single_note', v_note_id);
  return jsonb_build_object('preference_id', v_preference_id, 'note_id', v_note_id);
end;
$$;

CREATE OR REPLACE FUNCTION "public"."regrant_child_grant"("p_grant_id" bigint) RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_old_grant public.child_grants;
  v_new_grant public.child_grants;
  v_actor_account_id bigint := public.current_context_id();
  v_target_account_id bigint;
  v_lock_account_id bigint;
  v_lock_accounts bigint[];
  v_run_id bigint;
  v_token text;
begin
  select * into v_old_grant from public.child_grants where id = p_grant_id;
  select account_id into v_target_account_id
  from public.singles where id = v_old_grant.target_single_id for share;
  if not found
     or v_actor_account_id is null
     or v_actor_account_id <> v_old_grant.proposer_account_id
     or v_target_account_id is null
     or not exists (
       select 1 from public.account_members am
       where am.account_id = v_actor_account_id and am.user_id = auth.uid()
         and am.status = 'active' and am.role in ('parent_admin', 'self_manager')
     ) then
    raise exception 'child grant % not found or not authorized to re-grant', p_grant_id;
  end if;

  v_lock_accounts := array[
    v_old_grant.proposer_account_id,
    v_old_grant.grantee_account_id,
    v_old_grant.severed_by_account_id,
    v_target_account_id,
    v_actor_account_id
  ];
  for v_lock_account_id in
    select distinct account_id
    from unnest(v_lock_accounts) requested(account_id)
    where account_id is not null
    order by account_id
  loop
    perform public.account_storage_lock(v_lock_account_id);
  end loop;
  perform public.demo_lock_account_axes(v_lock_accounts, 'update');

  select * into v_old_grant from public.child_grants where id = p_grant_id for update;
  select account_id into v_target_account_id
  from public.singles where id = v_old_grant.target_single_id for share;
  if not found
     or v_actor_account_id is null
     or v_actor_account_id <> v_old_grant.proposer_account_id
     or v_target_account_id is null
     or not exists (
       select 1 from public.account_members am
       where am.account_id = v_actor_account_id and am.user_id = auth.uid()
         and am.status = 'active' and am.role in ('parent_admin', 'self_manager')
     ) then
    raise exception 'child grant % not found or not authorized to re-grant', p_grant_id;
  end if;
  if v_old_grant.status not in ('severed', 'revoked', 'expired') then
    raise exception 'child grant % cannot be re-granted (status %)', p_grant_id, v_old_grant.status
      using errcode = 'check_violation';
  end if;

  -- An active demo regrant is an interaction on a manifest-owned graph.  The
  -- actor and both endpoints must resolve to the same run before the new row
  -- is inserted; the row and manifest receipt then commit together.
  select dr.id into v_run_id
  from public.demo_runs dr
  join public.demo_run_accounts dra on dra.run_id = dr.id
  where dr.status = 'active' and dra.account_id = v_actor_account_id
  order by dr.id desc limit 1;
  if v_run_id is not null then
    perform public.demo_assert_same_active_run(
      array[v_actor_account_id, v_old_grant.proposer_account_id, v_target_account_id],
      'child grant re-grant'
    );
  end if;

  v_token := encode(extensions.gen_random_bytes(32), 'hex');
  insert into public.child_grants (
    proposer_account_id, target_single_id, token_hash, expires_at, access_level
  ) values (
    v_old_grant.proposer_account_id, v_old_grant.target_single_id,
    encode(extensions.digest(v_token, 'sha256'), 'hex'), now() + interval '7 days',
    v_old_grant.access_level
  ) returning * into v_new_grant;
  if v_run_id is not null then
    insert into public.demo_run_resources (run_id, resource_type, resource_id)
    values (v_run_id, 'child_grant', v_new_grant.id);
  end if;
  return v_token;
end;
$$;

-- Inbound email/attachment workers use a durable claim instead of an
-- unlocked demo-status read. The claim is acquired before the first external
-- write, is token-bound and idempotent, and is held through inbox insertion.
CREATE OR REPLACE FUNCTION public.claim_demo_ingest(p_account_id bigint, p_claim_token text, p_ttl_seconds integer DEFAULT 300)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_account_id bigint;
  v_run_id bigint;
  v_status text;
  v_hash text;
  v_expires_at timestamp with time zone;
  v_ttl integer := greatest(30, least(coalesce(p_ttl_seconds, 300), 900));
begin
  if p_claim_token is null or length(p_claim_token) < 16 or length(p_claim_token) > 256 then
    raise exception 'invalid demo ingest claim token' using errcode = '22023';
  end if;
  select id into v_account_id
  from public.accounts
  where id = p_account_id
  for key share;
  if v_account_id is null then
    raise exception 'demo ingest account does not exist' using errcode = 'foreign_key_violation';
  end if;
  select dr.id, dr.status
    into v_run_id, v_status
  from public.demo_run_accounts dra
  join public.demo_runs dr on dr.id = dra.run_id
  where dra.account_id = p_account_id
    and dr.status in ('seeding', 'active', 'clearing', 'failed')
  order by dr.id desc
  limit 1;
  if v_run_id is not null then
    return jsonb_build_object('outcome', 'blocked');
  end if;
  v_hash := encode(extensions.digest(p_claim_token, 'sha256'), 'hex');
  v_expires_at := clock_timestamp() + make_interval(secs => v_ttl);
  insert into public.demo_run_ingest_claims (
    run_id, account_id, claim_token_hash, state, updated_at, expires_at, released_at
  ) values (
    null, p_account_id, v_hash, 'active', clock_timestamp(), v_expires_at, null
  )
  on conflict (account_id, claim_token_hash) do update
    set account_id = excluded.account_id,
        state = 'active',
        updated_at = excluded.updated_at,
        expires_at = excluded.expires_at,
        released_at = null;
  return jsonb_build_object('outcome', 'claimed', 'run_id', null, 'expires_at', v_expires_at);
end;
$function$
;

CREATE OR REPLACE FUNCTION "public"."heartbeat_demo_ingest_claim"(
    "p_account_id" bigint,
    "p_claim_token" text,
    "p_ttl_seconds" integer DEFAULT 300
) RETURNS boolean
    LANGUAGE "plpgsql" VOLATILE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_hash text;
  v_ttl integer := greatest(30, least(coalesce(p_ttl_seconds, 300), 900));
begin
  if p_claim_token is null or length(p_claim_token) < 16 or length(p_claim_token) > 256 then
    return false;
  end if;
  v_hash := encode(extensions.digest(p_claim_token, 'sha256'), 'hex');
  update public.demo_run_ingest_claims
  set updated_at = clock_timestamp(), expires_at = clock_timestamp() + make_interval(secs => v_ttl)
  where account_id = p_account_id and claim_token_hash = v_hash
    and state = 'active' and expires_at > clock_timestamp();
  return found;
end;
$$;

CREATE OR REPLACE FUNCTION "public"."release_demo_ingest_claim"(
    "p_account_id" bigint,
    "p_claim_token" text
) RETURNS boolean
    LANGUAGE "plpgsql" VOLATILE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_hash text;
begin
  if p_claim_token is null or length(p_claim_token) < 16 or length(p_claim_token) > 256 then
    return false;
  end if;
  v_hash := encode(extensions.digest(p_claim_token, 'sha256'), 'hex');
  delete from public.demo_run_ingest_claims
  where account_id = p_account_id and claim_token_hash = v_hash;
  return true;
end;
$$;

CREATE OR REPLACE FUNCTION public.wait_for_demo_ingest_claims(p_run_id bigint, p_lease_token text, p_timeout_seconds integer DEFAULT 30)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_deadline timestamp with time zone := clock_timestamp()
    + make_interval(secs => greatest(1, least(coalesce(p_timeout_seconds, 30), 120)));
  v_active integer;
begin
  loop
    if not public.demo_run_lease_is_current(p_run_id, p_lease_token, 'clear') then
      raise exception 'demo ingest wait lost the clear lease' using errcode = '55000';
    end if;
    if exists (
      select 1 from public.demo_run_ingest_claims
      where state = 'active' and expires_at <= clock_timestamp()
        and (run_id = p_run_id or account_id in (
          select account_id from public.demo_run_accounts where run_id = p_run_id
        ))
    ) then
      raise exception 'stale demo ingest claim blocks clear' using errcode = '55P03';
    end if;
    select count(*)::integer into v_active
    from public.demo_run_ingest_claims
    where state = 'active' and (run_id = p_run_id or account_id in (
      select account_id from public.demo_run_accounts where run_id = p_run_id
    ));
    delete from public.demo_run_ingest_claims
    where state in ('released', 'expired')
      and (run_id = p_run_id or account_id in (
        select account_id from public.demo_run_accounts where run_id = p_run_id
      ));
    if v_active = 0 then return true; end if;
    if clock_timestamp() >= v_deadline then
      raise exception 'demo ingest claims are still active' using errcode = '55P03';
    end if;
    perform pg_sleep(0.05);
  end loop;
end;
$function$;

CREATE OR REPLACE FUNCTION "public"."wait_for_demo_ingest_account_claims"(
    "p_account_id" bigint,
    "p_timeout_seconds" integer DEFAULT 30
) RETURNS boolean
    LANGUAGE "plpgsql" VOLATILE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  v_deadline timestamp with time zone := clock_timestamp()
    + make_interval(secs => greatest(1, least(coalesce(p_timeout_seconds, 30), 120)));
  v_active integer;
begin
  loop
    if exists (
      select 1 from public.demo_run_ingest_claims
      where account_id = p_account_id
        and state = 'active'
        and expires_at <= clock_timestamp()
    ) then
      raise exception 'stale ordinary ingest claim blocks demo seed' using errcode = '55P03';
    end if;
    delete from public.demo_run_ingest_claims
    where account_id = p_account_id and state in ('released', 'expired');
    select count(*)::integer into v_active
    from public.demo_run_ingest_claims
    where account_id = p_account_id and state = 'active';
    if v_active = 0 then return true; end if;
    if clock_timestamp() >= v_deadline then
      raise exception 'ordinary ingest claims are still active' using errcode = '55P03';
    end if;
    perform pg_sleep(0.05);
  end loop;
end;
$$;

-- =====================================================================
-- Story 5xr: shidduch archive/delete, tombstone and Storage purge fence.
-- These definitions are intentionally kept together at the tail of the
-- declarative function dump. The migration carries the same function bodies.
-- =====================================================================

CREATE OR REPLACE FUNCTION public.account_storage_lock(p_account_id bigint)
RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
begin
  if p_account_id is null then
    raise exception 'account storage lock requires an account'
      using errcode = 'invalid_parameter_value';
  end if;
  -- Global storage-writer order: parent shidduch rows (ascending id) ->
  -- advisory fence -> child rows/queue. Writers without a parent take only
  -- this advisory fence. Account deletion enters the fence after locking all
  -- parents, then locks the account row for its final delete.
  perform pg_advisory_xact_lock(
    hashtextextended(format('myshadchan-account-storage:%s', p_account_id), 0)
  );
end;
$$;

-- Storage INSERT policies call this before accepting an account-prefixed
-- object. Holding the advisory lock until the transaction commits makes the
-- account-delete race deterministic: upload wins -> the delete sees the
-- object; delete wins -> the later upload sees no account.
CREATE OR REPLACE FUNCTION public.storage_account_write_allowed(p_account_id bigint)
RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
begin
  if p_account_id is null or p_account_id is distinct from public.current_context_id() then
    return false;
  end if;
  perform public.account_storage_lock(p_account_id);
  return exists (select 1 from public.accounts where id = p_account_id);
end;
$$;

-- Stable, path-blind tombstone policy helper. It accepts the legacy single
-- path grammar and the exact shidduch-owned grammar. Storage PUTs happen
-- before the catalog RPC, so the parent need not exist yet; the permanent
-- tombstone is the only post-delete fence.
CREATE OR REPLACE FUNCTION public.shidduch_storage_path_allowed(
  p_bucket text,
  p_name text
) RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO ''
AS $$
declare
  v_account_id bigint := public.current_context_id();
  v_shidduch_id bigint;
begin
  if v_account_id is null or p_bucket is null or p_name is null then
    return false;
  end if;

  if p_bucket = 'documents'
     and p_name ~ ('^' || v_account_id::text || '/resumes/single-[0-9]+/[^/]+$') then
    return true;
  end if;
  if p_bucket = 'documents'
     and p_name ~ ('^' || v_account_id::text || '/photos/(shared|private_parent)/single-[0-9]+/[^/]+$') then
    return true;
  end if;
  if p_bucket = 'entity-files'
     and p_name ~ '(^|/)(\.\.?)(/|$)' then
    return false;
  end if;
  if p_bucket = 'entity-files'
     and p_name ~ ('^' || v_account_id::text
       || '/single/[0-9]+/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(pdf|doc|docx|jpe?g|png)$') then
    return true;
  end if;
  if p_bucket = 'entity-files'
     and p_name ~ ('^' || v_account_id::text || '/single/[0-9]+/[^/]+$') then
    return exists (
      select 1
      from public.entity_files ef
      where ef.account_id = v_account_id
        and ef.target_type = 'single'
        and ef.target_id = split_part(p_name, '/', 3)::bigint
        and ef.storage_path = p_name
        and ef.slot is null
    );
  end if;
  if p_bucket = 'entity-files'
     and p_name ~ ('^' || v_account_id::text || '/(reference|shadchan|connection)/[0-9]+/[^/]+$') then
    return true;
  end if;

  if p_bucket = 'documents'
     and p_name ~ ('^' || v_account_id::text || '/resumes/[0-9]+/[^/]+$') then
    v_shidduch_id := split_part(p_name, '/', 3)::bigint;
  elsif p_bucket = 'documents'
     and p_name ~ ('^' || v_account_id::text || '/photos/(shared|private_parent)/[0-9]+/[^/]+$') then
    v_shidduch_id := split_part(p_name, '/', 4)::bigint;
  elsif p_bucket = 'entity-files'
     and p_name ~ ('^' || v_account_id::text || '/shidduch/[0-9]+/[^/]+$') then
    v_shidduch_id := split_part(p_name, '/', 3)::bigint;
  else
    return false;
  end if;

  return not exists (
    select 1
    from public.deleted_shidduch_tombstones t
    where t.account_id = v_account_id and t.shidduch_id = v_shidduch_id
  );
end;
$$;

CREATE OR REPLACE FUNCTION public.max_child_documents()
RETURNS integer
LANGUAGE sql IMMUTABLE
SET search_path TO ''
AS $function$
  select 4;
$function$;

CREATE OR REPLACE FUNCTION public.entity_files_target_guard()
RETURNS trigger
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
declare
  v_context_id bigint := public.current_context_id();
  v_account_id bigint := coalesce(v_context_id, new.account_id);
  v_parent_id bigint;
  v_mime_type text := lower(coalesce(new.mime_type, ''));
  v_legacy_update boolean := false;
begin
  if v_account_id is null or new.account_id is distinct from v_account_id then
    raise exception 'entity file account context mismatch'
      using errcode = 'insufficient_privilege';
  end if;
  if new.storage_path is null
     or new.storage_path !~ ('^' || v_account_id::text || '/' || new.target_type || '/' || new.target_id::text || '/[^/]+$')
     or new.storage_path ~ '(^|/)(\.\.?)(/|$)'
     or new.storage_path ~ '[*?]' then
    raise exception 'entity file storage path does not match its target'
      using errcode = 'check_violation';
  end if;

  if tg_op = 'UPDATE' then
    v_legacy_update := old.target_type = 'single'
      and old.slot is null
      and new.target_type = 'single'
      and new.slot is null
      and new.account_id = old.account_id
      and new.target_id = old.target_id
      and new.storage_path = old.storage_path;
  end if;
  if new.target_type = 'single' and not v_legacy_update then
    if new.slot is null then
      raise exception 'single document uploads require a paper slot'
        using errcode = 'check_violation';
    end if;
    if new.size_bytes < 1 or new.size_bytes > 8 * 1024 * 1024 then
      raise exception 'single document size must be between 1 byte and 8 MiB'
        using errcode = 'check_violation';
    end if;
    if v_mime_type not in (
      'application/pdf',
      'application/msword',
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      'image/jpeg',
      'image/png'
    ) then
      raise exception 'single document MIME type is not allowed'
        using errcode = 'check_violation';
    end if;
    if not (
      (v_mime_type = 'application/pdf' and lower(new.file_name) ~ '\.pdf$')
      or (v_mime_type = 'application/msword' and lower(new.file_name) ~ '\.doc$')
      or (v_mime_type = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
          and lower(new.file_name) ~ '\.docx$')
      or (v_mime_type = 'image/jpeg' and lower(new.file_name) ~ '\.jpe?g$')
      or (v_mime_type = 'image/png' and lower(new.file_name) ~ '\.png$')
    ) then
      raise exception 'single document file extension does not match MIME type'
        using errcode = 'check_violation';
    end if;
    if new.storage_path !~ ('^' || v_account_id::text || '/single/'
       || new.target_id::text || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.(pdf|doc|docx|jpe?g|png)$') then
      raise exception 'single document storage path must use an opaque UUID key'
        using errcode = 'check_violation';
    end if;
    if not (
      (v_mime_type = 'application/pdf' and new.storage_path ~ '\.pdf$')
      or (v_mime_type = 'application/msword' and new.storage_path ~ '\.doc$')
      or (v_mime_type = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
          and new.storage_path ~ '\.docx$')
      or (v_mime_type = 'image/jpeg' and new.storage_path ~ '\.jpe?g$')
      or (v_mime_type = 'image/png' and new.storage_path ~ '\.png$')
    ) then
      raise exception 'single document storage extension does not match MIME type'
        using errcode = 'check_violation';
    end if;
    select s.id into v_parent_id
    from public.singles s
    where s.id = new.target_id and s.account_id = v_account_id
    for update;
    perform public.account_storage_lock(v_account_id);
    if v_parent_id is null then
      raise exception 'entity file single target is missing'
        using errcode = 'foreign_key_violation';
    end if;
    if exists (
      select 1
      from public.entity_files ef
      where ef.account_id = v_account_id
        and ef.target_type = 'single'
        and ef.target_id = new.target_id
        and ef.slot is not null
        and (
          ef.deleted_at is null
          or ef.delete_undo_until is not null and ef.delete_undo_until >= now()
        )
        and ef.slot = new.slot
        and (tg_op <> 'UPDATE' or ef.id <> new.id)
    ) then
      raise exception 'single paper slot is already in use'
        using errcode = 'unique_violation';
    end if;
    if (
      select count(*)
      from public.entity_files ef
      where ef.account_id = v_account_id
        and ef.target_type = 'single'
        and ef.target_id = new.target_id
        and ef.slot is not null
        and (
          ef.deleted_at is null
          or ef.delete_undo_until is not null and ef.delete_undo_until >= now()
        )
        and (tg_op = 'UPDATE' and ef.id <> new.id or tg_op <> 'UPDATE')
    ) >= public.max_child_documents() - 2 then
      raise exception 'child document limit reached'
        using errcode = 'check_violation';
    end if;
  end if;

  if new.target_type = 'shidduch' then
    select s.id into v_parent_id
    from public.shidduchim s
    where s.id = new.target_id and s.account_id = v_account_id
    for update;
    perform public.account_storage_lock(v_account_id);
    if v_parent_id is null then
      raise exception 'entity file shidduch target is missing'
        using errcode = 'foreign_key_violation';
    end if;
    if exists (
      select 1 from public.deleted_shidduch_tombstones t
      where t.account_id = v_account_id and t.shidduch_id = new.target_id
    ) then
      raise exception 'entity file shidduch target is deleted'
        using errcode = 'foreign_key_violation';
    end if;
  end if;
  return new;
end;
$$;

CREATE OR REPLACE FUNCTION public.soft_delete_entity_file(p_entity_file_id bigint)
RETURNS TABLE(id bigint, delete_token text, undo_until timestamptz)
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO ''
AS $function$
declare
  v_account_id bigint := public.current_context_id();
  v_target_id bigint;
  v_token text := encode(extensions.gen_random_bytes(32), 'hex');
begin
  if v_account_id is null or auth.uid() is null
     or public.current_member_role() not in ('parent_admin', 'self_manager', 'helper', 'shadchan') then
    raise exception 'entity file changes are not available to this role'
      using errcode = 'insufficient_privilege';
  end if;
  select ef.target_id into v_target_id
  from public.entity_files ef
  where ef.id = p_entity_file_id and ef.account_id = v_account_id
    and ef.target_type = 'single';
  if v_target_id is null then
    raise exception 'entity file not found' using errcode = 'P0002';
  end if;
  perform 1 from public.singles s where s.id = v_target_id and s.account_id = v_account_id for update;
  if not found then
    raise exception 'entity file single target is missing' using errcode = 'P0002';
  end if;
  perform public.account_storage_lock(v_account_id);
  perform 1 from public.entity_files ef where ef.id = p_entity_file_id and ef.account_id = v_account_id for update;
  return query
  update public.entity_files ef
  set deleted_at = now(), delete_token = v_token,
      delete_undo_until = now() + interval '10 seconds'
  where ef.id = p_entity_file_id and ef.account_id = v_account_id
    and ef.deleted_at is null
  returning ef.id, ef.delete_token, ef.delete_undo_until;
end;
$function$;

CREATE OR REPLACE FUNCTION public.undo_entity_file_delete(
  p_entity_file_id bigint,
  p_delete_token text
) RETURNS SETOF public.entity_files
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO ''
AS $function$
declare
  v_account_id bigint := public.current_context_id();
  v_target_id bigint;
begin
  if v_account_id is null or auth.uid() is null
     or public.current_member_role() not in ('parent_admin', 'self_manager', 'helper', 'shadchan') then
    raise exception 'entity file changes are not available to this role'
      using errcode = 'insufficient_privilege';
  end if;
  select ef.target_id into v_target_id
  from public.entity_files ef
  where ef.id = p_entity_file_id and ef.account_id = v_account_id
    and ef.target_type = 'single';
  perform 1 from public.singles s where s.id = v_target_id and s.account_id = v_account_id for update;
  if not found then
    raise exception 'entity file single target is missing' using errcode = 'P0002';
  end if;
  perform public.account_storage_lock(v_account_id);
  return query
  update public.entity_files ef
  set deleted_at = null, delete_token = null, delete_undo_until = null
  where ef.id = p_entity_file_id and ef.account_id = v_account_id
    and ef.delete_token = p_delete_token
    and ef.delete_undo_until >= now()
  returning ef.*;
  if not found then
    raise exception 'entity file delete can no longer be undone' using errcode = 'P0002';
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_entity_file_delete(
  p_entity_file_id bigint,
  p_delete_token text
) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO ''
AS $function$
declare
  v_account_id bigint := public.current_context_id();
  v_target_id bigint;
  v_path text;
  v_deleted public.entity_files;
begin
  if v_account_id is null or auth.uid() is null
     or public.current_member_role() not in ('parent_admin', 'self_manager', 'helper', 'shadchan') then
    raise exception 'entity file changes are not available to this role'
      using errcode = 'insufficient_privilege';
  end if;
  if exists (
    select 1
    from public.storage_purge_queue q
    where q.account_id = v_account_id
      and q.kind = 'object'
      and q.bucket = 'entity-files'
      and q.delete_token = p_delete_token
  ) then
    return;
  end if;
  select ef.target_id, ef.storage_path into v_target_id, v_path
  from public.entity_files ef
  where ef.id = p_entity_file_id and ef.account_id = v_account_id
    and ef.target_type = 'single';
  perform 1 from public.singles s where s.id = v_target_id and s.account_id = v_account_id for update;
  if not found then
    raise exception 'entity file single target is missing' using errcode = 'P0002';
  end if;
  perform public.account_storage_lock(v_account_id);
  perform 1 from public.entity_files ef where ef.id = p_entity_file_id and ef.account_id = v_account_id for update;
  if v_path is null then
    raise exception 'entity file not found' using errcode = 'P0002';
  end if;
  if not exists (
    select 1 from public.entity_files ef
    where ef.id = p_entity_file_id and ef.account_id = v_account_id
      and ef.delete_token = p_delete_token and ef.delete_undo_until < now()
  ) then
    raise exception 'entity file delete is still undoable or has changed' using errcode = 'P0002';
  end if;
  delete from public.entity_files
  where id = p_entity_file_id and account_id = v_account_id
  returning * into v_deleted;
  insert into public.storage_purge_queue (
    account_id, kind, bucket, storage_path, delete_token
  ) values (
    v_account_id, 'object', 'entity-files', v_deleted.storage_path, p_delete_token
  )
  on conflict (account_id, kind, bucket, storage_path) where resume_id is null
  do update set delete_token = coalesce(public.storage_purge_queue.delete_token, excluded.delete_token),
                updated_at = now();
end;
$function$;

CREATE OR REPLACE FUNCTION public.finalize_expired_entity_file_deletes()
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO ''
AS $function$
declare
  v_account_id bigint := public.current_context_id();
  v_candidate record;
  v_deleted public.entity_files;
  v_count integer := 0;
begin
  if v_account_id is null or auth.uid() is null
     or public.current_member_role() not in ('parent_admin', 'self_manager', 'helper', 'shadchan') then
    raise exception 'entity file changes are not available to this role'
      using errcode = 'insufficient_privilege';
  end if;
  for v_candidate in
    select ef.id, ef.target_id, ef.delete_token
    from public.entity_files ef
    where ef.account_id = v_account_id
      and ef.target_type = 'single'
      and ef.deleted_at is not null
      and ef.delete_token is not null
      and ef.delete_undo_until < now()
    order by ef.target_id, ef.id
  loop
    perform 1
    from public.singles s
    where s.id = v_candidate.target_id and s.account_id = v_account_id
    for update;
    if not found then
      continue;
    end if;
    perform public.account_storage_lock(v_account_id);
    delete from public.entity_files ef
    where ef.id = v_candidate.id
      and ef.account_id = v_account_id
      and ef.delete_token = v_candidate.delete_token
      and ef.delete_undo_until < now()
    returning ef.* into v_deleted;
    if not found then
      continue;
    end if;
    insert into public.storage_purge_queue (
      account_id, kind, bucket, storage_path, delete_token
    ) values (
      v_account_id, 'object', 'entity-files', v_deleted.storage_path,
      v_deleted.delete_token
    )
    on conflict (account_id, kind, bucket, storage_path) where resume_id is null
    do update set delete_token = coalesce(public.storage_purge_queue.delete_token, excluded.delete_token),
                  updated_at = now();
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$function$;

CREATE OR REPLACE FUNCTION public.replace_entity_file(
  p_old_id bigint,
  p_storage_path text,
  p_file_name text,
  p_mime_type text,
  p_size_bytes bigint,
  p_slot text,
  p_visibility text
) RETURNS SETOF public.entity_files
LANGUAGE plpgsql SECURITY DEFINER
SET search_path TO ''
AS $function$
declare
  v_account_id bigint := public.current_context_id();
  v_target_id bigint;
  v_target_type text;
  v_old public.entity_files;
begin
  if v_account_id is null or auth.uid() is null
     or public.current_member_role() not in ('parent_admin', 'self_manager', 'helper', 'shadchan') then
    raise exception 'entity file changes are not available to this role'
      using errcode = 'insufficient_privilege';
  end if;
  select ef.target_type, ef.target_id into v_target_type, v_target_id
  from public.entity_files ef
  where ef.id = p_old_id and ef.account_id = v_account_id
  ;
  if v_target_type is null or v_target_type <> 'single' then
    raise exception 'single paper not found' using errcode = 'P0002';
  end if;
  perform 1 from public.singles s where s.id = v_target_id and s.account_id = v_account_id for update;
  if not found then
    raise exception 'entity file single target is missing' using errcode = 'P0002';
  end if;
  perform public.account_storage_lock(v_account_id);
  select ef.* into v_old from public.entity_files ef
  where ef.id = p_old_id and ef.account_id = v_account_id for update;
  if not found then
    raise exception 'single paper not found' using errcode = 'P0002';
  end if;
  if v_old.deleted_at is not null then
    raise exception 'The file is already being deleted.'
      using errcode = 'check_violation';
  end if;
  if p_slot not in ('paper_1', 'paper_2') or p_size_bytes < 1 or p_size_bytes > 8 * 1024 * 1024
     or lower(coalesce(p_mime_type, '')) not in ('application/pdf', 'application/msword', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document', 'image/jpeg', 'image/png')
     or not (
       (lower(p_mime_type) = 'application/pdf' and lower(p_file_name) ~ '\.pdf$')
       or (lower(p_mime_type) = 'application/msword' and lower(p_file_name) ~ '\.doc$')
       or (lower(p_mime_type) = 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
           and lower(p_file_name) ~ '\.docx$')
       or (lower(p_mime_type) = 'image/jpeg' and lower(p_file_name) ~ '\.jpe?g$')
       or (lower(p_mime_type) = 'image/png' and lower(p_file_name) ~ '\.png$')
     ) then
    raise exception 'file must be a PDF, Word, JPEG, or PNG no larger than 8 MiB' using errcode = 'check_violation';
  end if;
  delete from public.entity_files where id = v_old.id;
  return query
  insert into public.entity_files (
    account_id, target_type, target_id, storage_path, file_name, mime_type,
    size_bytes, visibility, slot
  ) values (
    v_account_id, 'single', v_target_id, p_storage_path, p_file_name,
    p_mime_type, p_size_bytes, coalesce(p_visibility, 'shared'), p_slot
  ) returning *;
  perform public.storage_purge_queue_object(v_account_id, 'entity-files', v_old.storage_path);
end;
$function$;

CREATE OR REPLACE FUNCTION public.shidduch_delete_tombstone()
RETURNS trigger
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
begin
  insert into public.deleted_shidduch_tombstones (account_id, shidduch_id, deleted_at)
  values (old.account_id, old.id, now())
  on conflict (account_id, shidduch_id) do nothing;
  return old;
end;
$$;

CREATE OR REPLACE FUNCTION public.storage_purge_path_referenced(
  p_bucket text,
  p_path text
) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path TO ''
AS $$
  select
    (p_bucket = 'documents' and exists (
      select 1
      from public.resumes r
      cross join lateral jsonb_array_elements(
        case when jsonb_typeof(r.files) = 'array' then r.files else '[]'::jsonb end
      ) f(value)
      where f.value->>'path' = p_path
         or f.value->>'source_inbox_attachment_path' = p_path
    ))
    or (p_bucket = 'documents' and exists (
      select 1 from public.resume_photos rp where rp.path = p_path
    ))
    or (p_bucket = 'entity-files' and exists (
      select 1 from public.entity_files ef where ef.storage_path = p_path
    ))
    or (p_bucket = 'attachments' and exists (
      select 1
      from public.inbox_items i
      cross join lateral jsonb_array_elements(
        case when jsonb_typeof(i.attachments) = 'array' then i.attachments else '[]'::jsonb end
      ) a(value)
      where a.value->>'path' = p_path
    ));
$$;

CREATE OR REPLACE FUNCTION public.storage_purge_queue_object(
  p_account_id bigint,
  p_bucket text,
  p_path text
) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
begin
  if p_bucket not in ('documents', 'entity-files')
     or p_path is null
     or public.storage_purge_path_referenced(p_bucket, p_path) then
    return;
  end if;
  insert into public.storage_purge_queue (account_id, kind, bucket, storage_path)
  values (p_account_id, 'object', p_bucket, p_path)
  on conflict do nothing;
end;
$$;

CREATE OR REPLACE FUNCTION public.storage_purge_queue_quarantine(
  p_account_id bigint,
  p_bucket text,
  p_path text,
  p_reason text
) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
begin
  if p_reason not in ('unsupported_path', 'legacy_path', 'unknown_bucket') then
    raise exception 'invalid Storage quarantine reason' using errcode = 'invalid_parameter_value';
  end if;
  insert into public.storage_purge_queue (account_id, kind, bucket, storage_path, reason)
  values (p_account_id, 'quarantine', p_bucket, p_path, p_reason)
  on conflict do nothing;
end;
$$;

CREATE OR REPLACE FUNCTION public.claim_shidduch_storage_purge()
RETURNS SETOF public.storage_purge_queue
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
declare
  v_account_id bigint := public.current_context_id();
begin
  if v_account_id is null or public.current_member_role() not in ('parent_admin', 'self_manager') then
    raise exception 'Storage purge is not available to this role'
      using errcode = 'insufficient_privilege';
  end if;
  perform public.account_storage_lock(v_account_id);
  return query
  update public.storage_purge_queue q
  set claimed_at = now(), attempt = q.attempt + 1, updated_at = now()
  from (
    select id
    from public.storage_purge_queue
    where account_id = v_account_id
      and not_before <= now()
      and not resume_file_partial
      and (claimed_at is null or claimed_at < now() - interval '5 minutes')
    order by id
    limit 100
    for update skip locked
  ) picked
  where q.id = picked.id
  returning q.*;
end;
$$;

CREATE OR REPLACE FUNCTION public.authorize_shidduch_storage_removal(
  p_kind text,
  p_bucket text,
  p_queue_path text,
  p_object_path text,
  p_resume_id bigint DEFAULT NULL::bigint,
  p_file_size bigint DEFAULT NULL::bigint,
  p_file_uploaded_at timestamptz DEFAULT NULL::timestamptz
) RETURNS boolean
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO ''
AS $$
declare
  v_account_id bigint := public.current_context_id();
begin
  if v_account_id is null or public.current_member_role() not in ('parent_admin', 'self_manager') then
    return false;
  end if;
  if (p_resume_id is null) <> (p_file_size is null)
     or (p_resume_id is null) <> (p_file_uploaded_at is null) then
    return false;
  end if;
  return exists (
    select 1
    from public.storage_purge_queue q
    where q.account_id = v_account_id
      and q.kind = p_kind
      and q.bucket = p_bucket
      and q.storage_path = p_queue_path
      and q.claimed_at is not null
      and not q.resume_file_partial
      and (
        (p_resume_id is null and q.resume_id is null)
        or (
          p_resume_id is not null
          and q.resume_id = p_resume_id
          and q.file_size = p_file_size
          and q.file_uploaded_at = p_file_uploaded_at
        )
      )
      and (
        (p_kind = 'object' and p_object_path = p_queue_path)
        or (p_kind = 'prefix' and p_object_path like p_queue_path || '%')
      )
  ) and not public.storage_purge_path_referenced(p_bucket, p_object_path);
end;
$$;

CREATE OR REPLACE FUNCTION public.ack_shidduch_storage_purge(
  p_kind text,
  p_bucket text,
  p_path text,
  p_resume_id bigint DEFAULT NULL::bigint,
  p_file_size bigint DEFAULT NULL::bigint,
  p_file_uploaded_at timestamptz DEFAULT NULL::timestamptz
) RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
declare
  v_account_id bigint := public.current_context_id();
  v_row public.storage_purge_queue;
begin
  if v_account_id is null or public.current_member_role() not in ('parent_admin', 'self_manager') then
    raise exception 'Storage purge is not available to this role'
      using errcode = 'insufficient_privilege';
  end if;
  if (p_resume_id is null) <> (p_file_size is null)
     or (p_resume_id is null) <> (p_file_uploaded_at is null) then
    raise exception 'Storage purge identity is incomplete'
      using errcode = 'invalid_parameter_value';
  end if;
  perform public.account_storage_lock(v_account_id);
  select * into v_row
  from public.storage_purge_queue
  where account_id = v_account_id
    and kind = p_kind and bucket = p_bucket and storage_path = p_path
    and claimed_at is not null
    and (
      (p_resume_id is null and resume_id is null)
      or (
        p_resume_id is not null
        and resume_id = p_resume_id
        and file_size = p_file_size
        and file_uploaded_at = p_file_uploaded_at
      )
    )
  for update;
  if not found then
    return false;
  end if;
  if v_row.kind = 'prefix' and v_row.phase = 1 then
    update public.storage_purge_queue
    set phase = 2, not_before = now() + interval '24 hours',
        claimed_at = null, updated_at = now()
    where id = v_row.id;
  else
    delete from public.storage_purge_queue where id = v_row.id;
  end if;
  return true;
end;
$$;

CREATE OR REPLACE FUNCTION public.account_storage_cleanup_fence(p_account_id bigint)
RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
declare
  v_lock_account_id bigint;
  v_lock_accounts bigint[];
begin
  -- Account deletion uses parent rows (singles, then shidduchim, ascending
  -- id) -> every related account's advisory fence in ascending account-id
  -- order -> every related account row in that same order. In particular,
  -- collect child-grant endpoints before taking any account row: the delete
  -- trigger takes KEY SHARE on those endpoints, so taking only the caller's
  -- row first can deadlock with an accepted-edit undo.
  select array_agg(lock_account_id order by lock_account_id)
  into v_lock_accounts
  from (
    select distinct lock_account_id
    from (
      select p_account_id as lock_account_id
      union all
      select g.proposer_account_id
      from public.child_grants g
      where g.proposer_account_id = p_account_id
         or g.grantee_account_id = p_account_id
         or g.severed_by_account_id = p_account_id
         or exists (
           select 1
           from public.singles s
           where s.id = g.target_single_id
             and s.account_id = p_account_id
         )
      union all
      select g.grantee_account_id
      from public.child_grants g
      where g.proposer_account_id = p_account_id
         or g.grantee_account_id = p_account_id
         or g.severed_by_account_id = p_account_id
         or exists (
           select 1
           from public.singles s
           where s.id = g.target_single_id
             and s.account_id = p_account_id
         )
      union all
      select g.severed_by_account_id
      from public.child_grants g
      where g.proposer_account_id = p_account_id
         or g.grantee_account_id = p_account_id
         or g.severed_by_account_id = p_account_id
         or exists (
           select 1
           from public.singles s
           where s.id = g.target_single_id
             and s.account_id = p_account_id
         )
      union all
      select s.account_id
      from public.child_grants g
      join public.singles s on s.id = g.target_single_id
      where g.proposer_account_id = p_account_id
         or g.grantee_account_id = p_account_id
         or g.severed_by_account_id = p_account_id
         or s.account_id = p_account_id
    ) endpoint_accounts
    where lock_account_id is not null
  ) ordered_accounts;

  perform 1
  from public.singles
  where account_id = p_account_id
  order by id
  for update;
  perform 1
  from public.shidduchim
  where account_id = p_account_id
  order by id
  for update;
  for v_lock_account_id in
    select unnest(coalesce(v_lock_accounts, array[]::bigint[]))
    order by 1
  loop
    perform public.account_storage_lock(v_lock_account_id);
  end loop;
  perform public.demo_lock_account_axes(v_lock_accounts, 'update');
  if not exists (select 1 from public.accounts where id = p_account_id) then
    return true;
  end if;
  return not exists (
    select 1 from public.storage_purge_queue where account_id = p_account_id
  ) and not exists (
    select 1
    from storage.objects
    where bucket_id in ('documents', 'entity-files', 'attachments')
      and (name = p_account_id::text or name like p_account_id::text || '/%')
  );
end;
$$;

revoke all on function public.entity_files_target_guard() from public, anon, authenticated;
revoke all on function public.shidduch_delete_tombstone() from public, anon, authenticated;
revoke all on function public.finalize_expired_entity_file_deletes() from public, anon;
grant execute on function public.finalize_expired_entity_file_deletes() to authenticated, service_role;

-- The routed lifecycle action exposes only this boolean lease state. Keep the
-- same parent-first lock order as claim/apply/delete so a status read cannot
-- deadlock with a delete or a worker lease transition.
CREATE OR REPLACE FUNCTION public.shidduch_read_in_progress(p_id bigint)
RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
declare
  v_account_id bigint := public.current_context_id();
  v_parent_id bigint;
begin
  if v_account_id is null or auth.uid() is null
     or public.current_member_role() not in ('parent_admin', 'self_manager') then
    return false;
  end if;
  select s.id into v_parent_id
  from public.shidduchim s
  where s.id = p_id and s.account_id = v_account_id
  for share;
  if v_parent_id is null then
    return false;
  end if;
  return exists (
    select 1
    from public.ai_reread_attempts a
    join public.resumes r on r.id = a.resume_id
    where r.shidduchim_id = p_id
      and r.account_id = v_account_id
      and a.status = 'in_progress'
      and a.lease_expires_at > now()
  );
end;
$$;

CREATE OR REPLACE FUNCTION public.resume_read_in_progress(p_resume_id bigint, p_path text)
RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
declare
  v_account_id bigint := public.current_context_id();
  v_resume_id bigint;
begin
  if v_account_id is null or auth.uid() is null
     or public.current_member_role() not in ('parent_admin', 'self_manager')
     or p_resume_id is null or p_path is null then
    return false;
  end if;
  select r.id into v_resume_id
  from public.resumes r
  where r.id = p_resume_id and r.account_id = v_account_id
  for share;
  if v_resume_id is null then
    return false;
  end if;
  return exists (
    select 1
    from public.ai_reread_attempts a
    where a.resume_id = v_resume_id
      and (a.file_identity is null or a.file_identity = p_path)
      and a.status = 'in_progress'
      and a.lease_expires_at > now()
  );
end;
$$;

-- Shadchan lifecycle is archive-only. The row and all of its links remain
-- restorable; active read paths and reminder label lookups exclude archived
-- rows. The account advisory fence is taken before the shadchan row lock so
-- this path shares the parent-first lifecycle order with account deletion.
CREATE OR REPLACE FUNCTION public.archive_shadchan(p_id bigint)
RETURNS SETOF public.shadchanim
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
declare
  v_account_id bigint := public.current_context_id();
  v_row public.shadchanim;
begin
  if v_account_id is null or auth.uid() is null
     or public.current_member_role() not in ('parent_admin', 'self_manager') then
    raise exception 'archive_shadchan requires an owning manager'
      using errcode = 'insufficient_privilege';
  end if;

  perform public.account_storage_lock(v_account_id);
  select s.* into v_row
  from public.shadchanim s
  where s.id = p_id and s.account_id = v_account_id
  for update;

  if not found then
    raise exception 'shadchan not found'
      using errcode = 'P0002';
  end if;
  if v_row.archived_at is not null then
    raise exception 'shadchan is already archived'
      using errcode = 'check_violation';
  end if;

  update public.shadchanim
  set archived_at = clock_timestamp()
  where id = p_id and account_id = v_account_id;

  -- Pending or leased reminder rows must not reach the mail worker while the
  -- target is archived. Restore below changes these rows back to pending so
  -- an Undo re-arms the same due task without creating a duplicate row.
  update public.task_notifications tn
  set status = 'skipped',
      error = 'shadchan archived',
      claimed_at = null,
      next_attempt_at = null
  from public.tasks t
  where tn.task_id = t.id
    and t.account_id = v_account_id
    and t.target_type = 'shadchan'
    and t.target_id = p_id
    and tn.account_id = v_account_id
    and tn.status in ('pending', 'sending');

  return query select * from public.shadchanim
  where id = p_id and account_id = v_account_id;
end;
$$;

CREATE OR REPLACE FUNCTION public.restore_shadchan(p_id bigint)
RETURNS SETOF public.shadchanim
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
declare
  v_account_id bigint := public.current_context_id();
  v_row public.shadchanim;
begin
  if v_account_id is null or auth.uid() is null
     or public.current_member_role() not in ('parent_admin', 'self_manager') then
    raise exception 'restore_shadchan requires an owning manager'
      using errcode = 'insufficient_privilege';
  end if;

  perform public.account_storage_lock(v_account_id);
  select s.* into v_row
  from public.shadchanim s
  where s.id = p_id and s.account_id = v_account_id
  for update;

  if not found then
    raise exception 'shadchan not found'
      using errcode = 'P0002';
  end if;

  -- Restore is intentionally idempotent: a repeated Undo is a harmless
  -- success, while an archive attempt above reports its already-archived
  -- state clearly to the caller.
  if v_row.archived_at is not null then
    update public.shadchanim
    set archived_at = null
    where id = p_id and account_id = v_account_id;

    update public.task_notifications tn
    set status = 'pending',
        error = null,
        claimed_at = null,
        next_attempt_at = null
    from public.tasks t
    where tn.task_id = t.id
      and t.account_id = v_account_id
      and t.target_type = 'shadchan'
      and t.target_id = p_id
      and tn.account_id = v_account_id
      and tn.status = 'skipped'
      and tn.error = 'shadchan archived';
  end if;

  return query select * from public.shadchanim
  where id = p_id and account_id = v_account_id;
end;
$$;

CREATE OR REPLACE FUNCTION public.archive_shidduch(p_id bigint)
RETURNS SETOF public.shidduchim
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
declare
  v_account_id bigint := public.current_context_id();
  v_row public.shidduchim;
begin
  if v_account_id is null or auth.uid() is null
     or public.current_member_role() not in ('parent_admin', 'self_manager') then
    raise exception 'archive_shidduch requires an owning manager'
      using errcode = 'insufficient_privilege';
  end if;
  select s.* into v_row from public.shidduchim s
  where s.id = p_id and s.account_id = v_account_id
  for update;
  perform public.account_storage_lock(v_account_id);
  if not found then return; end if;
  update public.shidduchim set archived_at = coalesce(archived_at, now()) where id = p_id;
  return query select * from public.shidduch_row(p_id);
end;
$$;

CREATE OR REPLACE FUNCTION public.restore_shidduch(p_id bigint)
RETURNS SETOF public.shidduchim
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
declare
  v_account_id bigint := public.current_context_id();
  v_row public.shidduchim;
begin
  if v_account_id is null or auth.uid() is null
     or public.current_member_role() not in ('parent_admin', 'self_manager') then
    raise exception 'restore_shidduch requires an owning manager'
      using errcode = 'insufficient_privilege';
  end if;
  select s.* into v_row from public.shidduchim s
  where s.id = p_id and s.account_id = v_account_id
  for update;
  perform public.account_storage_lock(v_account_id);
  if not found then return; end if;
  update public.shidduchim set archived_at = null where id = p_id;
  return query select * from public.shidduch_row(p_id);
end;
$$;

CREATE OR REPLACE FUNCTION public.delete_shidduch(p_id bigint)
RETURNS SETOF public.shidduchim
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
declare
  v_account_id bigint := public.current_context_id();
  v_shidduch public.shidduchim;
  v_resume public.resumes;
  v_file jsonb;
  v_path text;
  v_prefix text;
begin
  if v_account_id is null or auth.uid() is null
     or public.current_member_role() not in ('parent_admin', 'self_manager') then
    raise exception 'delete_shidduch requires an owning manager'
      using errcode = 'insufficient_privilege';
  end if;
  select s.* into v_shidduch from public.shidduchim s
  where s.id = p_id and s.account_id = v_account_id
  for update;
  perform public.account_storage_lock(v_account_id);
  if not found then return; end if;

  if exists (
    select 1
    from public.ai_reread_attempts a
    join public.resumes r on r.id = a.resume_id
    where r.shidduchim_id = p_id
      and a.status = 'in_progress'
      and a.lease_expires_at > now()
  ) then
    raise exception 'Please wait: this resume is being made easy to read.'
      using errcode = '55P03';
  end if;

  for v_resume in
    select r.* from public.resumes r where r.shidduchim_id = p_id
  loop
    if jsonb_typeof(v_resume.files) = 'array' then
      for v_file in select value from jsonb_array_elements(v_resume.files) loop
        v_path := v_file->>'path';
        if v_path is null or v_path = v_file->>'source_inbox_attachment_path' then
          continue;
        elsif v_path ~ ('^' || v_account_id::text || '/resumes/' || p_id::text || '/[^/]+$')
              and not v_path ~ '(^|/)(\.\.?)(/|$)' and not v_path ~ '[*?]' then
          perform public.storage_purge_queue_object(v_account_id, 'documents', v_path);
        else
          perform public.storage_purge_queue_quarantine(v_account_id, 'documents', v_path, 'unsupported_path');
        end if;
      end loop;
    end if;
  end loop;

  for v_path in
    select rp.path
    from public.resume_photos rp
    join public.resumes r on r.id = rp.resume_id
    where r.shidduchim_id = p_id
  loop
    if v_path ~ ('^' || v_account_id::text || '/photos/(shared|private_parent)/' || p_id::text || '/[^/]+$')
       and not v_path ~ '(^|/)(\.\.?)(/|$)' and not v_path ~ '[*?]' then
      perform public.storage_purge_queue_object(v_account_id, 'documents', v_path);
    else
      perform public.storage_purge_queue_quarantine(v_account_id, 'documents', v_path, 'unsupported_path');
    end if;
  end loop;

  for v_path in
    select ef.storage_path
    from public.entity_files ef
    where ef.account_id = v_account_id
      and ef.target_type = 'shidduch' and ef.target_id = p_id
  loop
    if v_path ~ ('^' || v_account_id::text || '/shidduch/' || p_id::text || '/[^/]+$')
       and not v_path ~ '(^|/)(\.\.?)(/|$)' and not v_path ~ '[*?]' then
      perform public.storage_purge_queue_object(v_account_id, 'entity-files', v_path);
    else
      perform public.storage_purge_queue_quarantine(v_account_id, 'entity-files', v_path, 'unsupported_path');
    end if;
  end loop;

  foreach v_prefix in array array[
    v_account_id::text || '/resumes/' || p_id::text || '/',
    v_account_id::text || '/photos/shared/' || p_id::text || '/',
    v_account_id::text || '/photos/private_parent/' || p_id::text || '/',
    v_account_id::text || '/shidduch/' || p_id::text || '/'
  ] loop
    insert into public.storage_purge_queue (account_id, kind, bucket, storage_path)
    values (
      v_account_id, 'prefix',
      case when v_prefix like '%/shidduch/%' then 'entity-files' else 'documents' end,
      v_prefix
    ) on conflict do nothing;
  end loop;

  delete from public.shidduchim where id = p_id and account_id = v_account_id;
  return;
end;
$$;

CREATE OR REPLACE FUNCTION public.delete_owned_inbox_shidduch(
  p_id bigint,
  p_single_id bigint DEFAULT NULL,
  p_created_at timestamp with time zone DEFAULT NULL
) RETURNS boolean
LANGUAGE plpgsql VOLATILE SECURITY DEFINER
SET search_path TO ''
AS $$
declare
  v_account_id bigint := public.current_context_id();
begin
  if v_account_id is null or public.current_member_role() not in ('parent_admin', 'self_manager') then
    raise exception 'Inbox suggestion cleanup requires an owning manager'
      using errcode = 'insufficient_privilege';
  end if;
  if not exists (
    select 1 from public.shidduchim s
    where s.id = p_id and s.account_id = v_account_id
      and s.name_en is null
      and (p_single_id is null or s.single_id = p_single_id)
      and (p_created_at is null or s.created_at = p_created_at)
  ) then
    return false;
  end if;
  perform public.delete_shidduch(p_id);
  return true;
end;
$$;

-- Updated row shape used by all SETOF shidduchim RPCs. archived_at is the
-- physical tail column and therefore the final expression in this projection.

CREATE OR REPLACE FUNCTION public.add_resume_reference_to_shidduch(
  p_shidduchim_id bigint,
  p_name_en text DEFAULT NULL,
  p_name_he text DEFAULT NULL,
  p_relationship text DEFAULT NULL,
  p_phone text DEFAULT NULL
) RETURNS jsonb
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO ''
    AS $$
declare
  v_account_id bigint := public.current_context_id();
  v_parent_id bigint;
  v_reference_id bigint;
  v_link_id bigint;
  v_name_norm text;
  v_phone_norm text;
  v_name_matches bigint[];
  v_phone_matches bigint[];
  v_combined_matches bigint[];
  v_ambiguous_ids bigint[];
  v_created boolean := false;
begin
  if v_account_id is null then raise exception 'no account context for add_resume_reference_to_shidduch'; end if;
  if public.current_member_role() = 'single' then
    raise exception 'a single cannot create references' using errcode = 'insufficient_privilege';
  end if;
  select s.id into v_parent_id
  from public.shidduchim s
  where s.id = p_shidduchim_id and s.account_id = v_account_id
  for update;
  if v_parent_id is null then
    raise exception 'shidduch % not found in current account', p_shidduchim_id;
  end if;
  perform public.account_storage_lock(v_account_id);
  v_name_norm := public.normalize_identity_text(coalesce(p_name_en, p_name_he));
  v_phone_norm := public.normalize_phone(p_phone);
  if v_name_norm is null and v_phone_norm is null then
    raise exception 'a reference needs a name or phone number' using errcode = 'invalid_parameter_value';
  end if;
  select array_agg(r.id order by r.id) into v_name_matches from public."references" r
    where r.account_id = v_account_id and v_name_norm is not null
      and (r.name_norm_en = v_name_norm or r.name_norm_he = v_name_norm);
  select array_agg(r.id order by r.id) into v_phone_matches from public."references" r
    where r.account_id = v_account_id and v_phone_norm is not null and r.phone_norm = v_phone_norm;
  select array_agg(r.id order by r.id) into v_combined_matches from public."references" r
    where r.account_id = v_account_id and v_phone_norm is not null and v_name_norm is not null
      and r.phone_norm = v_phone_norm and (r.name_norm_en = v_name_norm or r.name_norm_he = v_name_norm);
  if v_phone_norm is not null then
    if coalesce(cardinality(v_combined_matches), 0) = 1 then v_reference_id := v_combined_matches[1];
    elsif coalesce(cardinality(v_combined_matches), 0) > 1 then v_ambiguous_ids := v_combined_matches;
    elsif coalesce(cardinality(v_phone_matches), 0) = 1 then
      if exists (select 1 from public."references" r where r.id = v_phone_matches[1] and r.account_id = v_account_id
        and ((r.name_norm_en is null and r.name_norm_he is null) or r.name_norm_en = v_name_norm or r.name_norm_he = v_name_norm))
      then v_reference_id := v_phone_matches[1];
      else
        v_ambiguous_ids := v_phone_matches;
        if coalesce(cardinality(v_name_matches), 0) > 0 then
          v_ambiguous_ids := v_ambiguous_ids || v_name_matches;
        end if;
      end if;
    elsif coalesce(cardinality(v_phone_matches), 0) > 1 then v_ambiguous_ids := v_phone_matches;
    elsif coalesce(cardinality(v_name_matches), 0) > 0 then v_ambiguous_ids := v_name_matches;
    end if;
  elsif coalesce(cardinality(v_name_matches), 0) = 1 then v_reference_id := v_name_matches[1];
  elsif coalesce(cardinality(v_name_matches), 0) > 1 then v_ambiguous_ids := v_name_matches;
  end if;
  if v_ambiguous_ids is not null then
    return jsonb_build_object('status', 'ambiguous', 'reference_id', null, 'link_id', null, 'candidates', coalesce((
      select jsonb_agg(jsonb_build_object('id', r.id, 'name_en', r.name_en, 'name_he', r.name_he, 'phone', r.phone, 'relationship', r.relationship) order by r.id)
      from public."references" r where r.account_id = v_account_id and r.id = any(v_ambiguous_ids)), '[]'::jsonb));
  end if;
  if v_reference_id is null then
    insert into public."references" (account_id, name_en, name_he, relationship, phone)
      values (v_account_id, p_name_en, p_name_he, p_relationship, p_phone) returning id into v_reference_id;
    v_created := true;
  end if;
  select rl.id into v_link_id from public.reference_links rl
    where rl.account_id = v_account_id and rl.reference_id = v_reference_id and rl.shidduchim_id = p_shidduchim_id limit 1;
  if v_link_id is null then
    insert into public.reference_links (account_id, reference_id, shidduchim_id, call_status, relationship_override)
      values (v_account_id, v_reference_id, p_shidduchim_id, 'not_started', p_relationship) returning id into v_link_id;
    insert into public.interactions (account_id, target_type, target_id, scope, reference_link_id, kind, body, metadata)
      values (v_account_id, 'reference', v_reference_id, 'shidduch', v_link_id, 'link_created', null,
        jsonb_build_object('shidduchim_id', p_shidduchim_id, 'source', 'resume_reference_add'));
  end if;
  return jsonb_build_object('status', case when v_created then 'created' else 'linked' end,
    'reference_id', v_reference_id, 'link_id', v_link_id, 'candidates', '[]'::jsonb);
end;
$$;
