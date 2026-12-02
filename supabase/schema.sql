-- Supabase SQL 편집기에 붙여 넣어 실행하세요.

create table if not exists public.conversations (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  role text not null check (role in ('user', 'assistant')),
  content text not null,
  tip text not null default '',
  created_at timestamptz not null default now()
);

create index if not exists messages_conversation_created_idx
  on public.messages (conversation_id, created_at);

create table if not exists public.word_saves (
  id text primary key,
  known jsonb not null default '{}'::jsonb,
  custom jsonb not null default '[]'::jsonb,
  voice boolean not null default false,
  mix boolean not null default false,
  deck text not null default 'all',
  mode text not null default 'card',
  updated_at timestamptz not null default now()
);

alter table public.conversations enable row level security;
alter table public.messages enable row level security;
alter table public.word_saves enable row level security;

drop policy if exists conversations_all on public.conversations;
create policy conversations_all on public.conversations
  for all using (true) with check (true);

drop policy if exists messages_all on public.messages;
create policy messages_all on public.messages
  for all using (true) with check (true);

drop policy if exists word_saves_all on public.word_saves;
create policy word_saves_all on public.word_saves
  for all using (true) with check (true);
