-- Local stand-ins for the studio / storage objects the user-cases migration reads.
create schema if not exists studio; create schema if not exists storage;
create table if not exists studio.file_search_stores(id uuid default gen_random_uuid(), store_name text, is_default boolean);
create table if not exists studio.knowledge_sources(id uuid primary key default gen_random_uuid(), title text, source_type text);
create table if not exists studio.medical_documents(id uuid primary key default gen_random_uuid(), title text, source_id uuid);
create table if not exists studio.document_search_indexes(document_id uuid, status text);
create table if not exists storage.buckets(id text primary key, name text, public boolean, file_size_limit bigint, allowed_mime_types text[]);
create table if not exists storage.objects(id uuid default gen_random_uuid(), bucket_id text, name text);
alter table storage.objects enable row level security;
create or replace function storage.foldername(n text) returns text[] language sql immutable as $$ select string_to_array(n,'/') $$;
grant usage on schema storage to authenticated, anon; grant insert, select, delete on storage.objects to authenticated;
insert into studio.file_search_stores(store_name, is_default) values ('stores/test', true);
with s as (insert into studio.knowledge_sources(title, source_type) values ('Harrison''s Principles','textbook'),('Some guideline','guideline') returning id, title),
     d as (insert into studio.medical_documents(title, source_id) select title, id from s returning id)
insert into studio.document_search_indexes(document_id, status) select id, 'active' from d;
-- Live columns the simplified replica leaves out.
alter table public.simulator_cases add column if not exists difficulty text, add column if not exists est_minutes integer,
  add column if not exists rubric jsonb, add column if not exists guidelines text;
