-- Count to Sleep — anonymous usage analytics
-- Paste this whole file into Supabase → SQL Editor → Run.
-- No login, no names, no emails, no IP addresses. Each phone gets a random ID.

-- 1. One table: every event the app sends
create table if not exists cts_events (
  id          bigint generated always as identity primary key,
  created_at  timestamptz not null default now(),
  device_id   uuid not null,                 -- random ID made on the phone, stored in its browser
  event       text not null,                 -- app_open | session_start | session_complete | session_stop | voice_preview | share
  props       jsonb not null default '{}',   -- details, e.g. {"pace":"slower","sound":"rain"}
  os          text,                          -- iOS / Android / Windows / Mac / Other
  browser     text,                          -- Safari / Chrome / Samsung / Firefox / Edge / Other
  is_pwa      boolean,                       -- opened from home-screen icon?
  lang        text,
  tz          text,
  screen      text,
  app_version text
);
create index if not exists cts_events_device_idx  on cts_events (device_id);
create index if not exists cts_events_created_idx on cts_events (created_at);

-- 2. Security: the app may only ADD rows. Nobody with the public key can read them.
alter table cts_events enable row level security;
grant insert on table cts_events to anon;   -- allow the app (public key) to add rows
drop policy if exists "app can insert events" on cts_events;
create policy "app can insert events" on cts_events
  for insert to anon
  with check (
    event in ('app_open','session_start','session_complete','session_stop','voice_preview','share')
    and pg_column_size(props) < 2000
  );

-- 3. Ready-made reports (read them in the Supabase Table Editor / SQL Editor)
--    Times are in India time.

-- Daily summary: opens, unique phones, sessions, how many finished the countdown
create or replace view cts_daily as
select
  (created_at at time zone 'Asia/Kolkata')::date                      as day,
  count(*) filter (where event = 'app_open')                          as opens,
  count(distinct device_id)                                           as unique_devices,
  count(*) filter (where event = 'session_start')                     as sessions_started,
  count(*) filter (where event = 'session_complete')                  as sessions_completed,
  count(*) filter (where event = 'session_stop')                      as sessions_stopped_early,
  round(100.0 * count(*) filter (where event = 'session_complete')
        / nullif(count(*) filter (where event = 'session_start'), 0)) as completion_pct
from cts_events
group by 1
order by 1 desc;

-- One row per phone: when it first/last came, how often it's used
create or replace view cts_devices as
select
  device_id,
  min(created_at at time zone 'Asia/Kolkata')                                        as first_seen,
  max(created_at at time zone 'Asia/Kolkata')                                        as last_seen,
  count(distinct (created_at at time zone 'Asia/Kolkata')::date)                     as days_active,
  count(*) filter (where event = 'session_start')                                    as sessions,
  (array_agg(os order by created_at desc))[1]                                        as os,
  bool_or(is_pwa)                                                                    as ever_installed
from cts_events
group by device_id
order by last_seen desc;

-- Which settings people pick
create or replace view cts_settings as
select
  props->>'pace'  as pace,
  props->>'sound' as sound,
  props->>'mode'  as count_from,
  count(*)        as sessions
from cts_events
where event = 'session_start'
group by 1, 2, 3
order by sessions desc;

-- Where people tap Stop (a stop near 100 = didn't like it; a stop near 1 = still awake)
create or replace view cts_stops as
select
  ((props->>'at')::int / 10) * 10 as stopped_around_number,
  count(*)                        as times
from cts_events
where event = 'session_stop' and props ? 'at'
group by 1
order by 1 desc;

-- Do new phones come back? (new devices per day, and how many returned on a later day)
create or replace view cts_retention as
with d as (
  select device_id,
         min((created_at at time zone 'Asia/Kolkata')::date)  as first_day,
         array_agg(distinct (created_at at time zone 'Asia/Kolkata')::date) as days
  from cts_events group by device_id
)
select
  first_day,
  count(*)                                                                   as new_devices,
  count(*) filter (where exists (select 1 from unnest(days) x where x >  first_day))      as came_back,
  count(*) filter (where exists (select 1 from unnest(days) x where x >= first_day + 7)) as came_back_after_7_days
from d
group by first_day
order by first_day desc;

-- Keep the reports private (views would otherwise be readable with the public key)
revoke all on cts_daily, cts_devices, cts_settings, cts_stops, cts_retention from anon, authenticated;
