-- จำลองส่วนของ Supabase ที่ migration ใช้ (เฉพาะสำหรับตรวจใน PGlite)
create role anon nologin;
create role authenticated nologin;
create role service_role nologin bypassrls;
grant anon, authenticated, service_role to postgres;

create schema extensions;
grant usage on schema extensions to anon, authenticated, service_role;
create schema auth;
grant usage on schema auth to anon, authenticated, service_role;
grant usage on schema public to anon, authenticated, service_role;

create table auth.users (
  instance_id uuid, id uuid primary key, aud text, role text, email text,
  encrypted_password text, email_confirmed_at timestamptz,
  raw_app_meta_data jsonb, raw_user_meta_data jsonb,
  created_at timestamptz, updated_at timestamptz,
  confirmation_token text, recovery_token text, email_change_token_new text, email_change text
);
create table auth.identities (
  id uuid primary key, user_id uuid references auth.users(id), provider_id text, provider text,
  identity_data jsonb, last_sign_in_at timestamptz, created_at timestamptz, updated_at timestamptz
);

create function auth.uid() returns uuid language sql stable as $$
  select coalesce(
    nullif(current_setting('request.jwt.claim.sub', true), ''),
    (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub')
  )::uuid
$$;
create function auth.jwt() returns jsonb language sql stable as $$
  select coalesce(nullif(current_setting('request.jwt.claims', true), ''), '{}')::jsonb
$$;
grant execute on function auth.uid(), auth.jwt() to anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- pgTAP shim (เฉพาะ subset ที่ test ใช้)
-- ---------------------------------------------------------------------------
create table extensions.__tap (n serial, ok boolean, descr text, diag text);
grant all on extensions.__tap to public;
grant all on sequence extensions.__tap_n_seq to public;

create function extensions.plan(int) returns text language sql as $$ select '1..' || $1 $$;
create function extensions.ok(boolean, text) returns text language plpgsql as $$
begin
  insert into extensions.__tap(ok, descr) values (coalesce($1, false), $2);
  return case when coalesce($1,false) then 'ok' else 'not ok' end || ' - ' || $2;
end $$;
create function extensions.is(anyelement, anyelement, text) returns text language plpgsql as $$
begin
  insert into extensions.__tap(ok, descr, diag)
  values ($1 is not distinct from $2, $3, format('have: %s want: %s', $1, $2));
  return $3;
end $$;
create function extensions.throws_ok(text, char(5), text, text) returns text language plpgsql as $$
begin
  begin
    execute $1;
    insert into extensions.__tap(ok, descr, diag) values (false, $4, 'no error raised');
  exception when others then
    insert into extensions.__tap(ok, descr, diag)
    values (($2 is null or sqlstate = $2) and ($3 is null or sqlerrm = $3), $4,
            format('got %s: %s', sqlstate, sqlerrm));
  end;
  return $4;
end $$;
create function extensions.lives_ok(text, text) returns text language plpgsql as $$
begin
  begin
    execute $1;
    insert into extensions.__tap(ok, descr) values (true, $2);
  exception when others then
    insert into extensions.__tap(ok, descr, diag) values (false, $2, format('%s: %s', sqlstate, sqlerrm));
  end;
  return $2;
end $$;
create function extensions.finish() returns setof text language sql as $$ select 'done' $$;
grant execute on all functions in schema extensions to public;
alter role postgres set search_path = "$user", public, extensions;

-- pg_net / pg_cron / vault stub (ไม่ส่งออกจริง ไม่ตั้งเวลาจริง)
create schema net;
create function net.http_post(url text, body jsonb default '{}', params jsonb default '{}',
                              headers jsonb default '{}', timeout_milliseconds integer default 5000)
returns bigint language sql as $$ select 1::bigint $$;
create schema cron;
create table cron.job (jobid serial primary key, jobname text unique, schedule text, command text);
create function cron.schedule(job_name text, schedule text, command text) returns bigint language sql as $$
  insert into cron.job (jobname, schedule, command) values ($1, $2, $3)
  on conflict (jobname) do update set schedule = excluded.schedule, command = excluded.command
  returning jobid::bigint
$$;
create function cron.unschedule(job_name text) returns boolean language sql as $$
  delete from cron.job where jobname = $1; select true
$$;
create schema vault;
create table vault.secrets (id uuid primary key default gen_random_uuid(), secret text, name text, description text);
create view vault.decrypted_secrets as select id, name, secret as decrypted_secret from vault.secrets;
create function vault.create_secret(new_secret text, new_name text default null, new_description text default '')
returns uuid language sql as $$
  insert into vault.secrets (secret, name, description) values ($1, $2, $3) returning id
$$;
create function vault.update_secret(secret_id uuid, new_secret text) returns void language sql as $$
  update vault.secrets set secret = $2 where id = $1
$$;

create publication supabase_realtime;

-- storage stub
create schema storage;
grant usage on schema storage to anon, authenticated, service_role;
create table storage.buckets (id text primary key, name text, public boolean, file_size_limit bigint, allowed_mime_types text[]);
create table storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text references storage.buckets(id), name text, owner uuid);
alter table storage.objects enable row level security;
grant all on storage.objects to anon, authenticated, service_role;
