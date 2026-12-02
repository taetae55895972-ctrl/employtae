-- 로그인 사용자별로 대화와 단어 기록을 나누는 설계안입니다.
-- 앱이 로그인 토큰을 보내도록 바뀐 뒤에 실행하세요.
-- 지금 실행하면 본인 행만 허용되어 현재 저장이 막힙니다.

alter table public.conversations
  add column if not exists user_id uuid references auth.users(id) on delete cascade;

create index if not exists conversations_user_updated_idx
  on public.conversations (user_id, updated_at desc);

create table if not exists public.study_settings (
  user_id uuid primary key references auth.users(id) on delete cascade,
  voice boolean not null default false,
  mix boolean not null default false,
  deck text not null default 'all'
    check (deck in ('all', 'daily', 'food', 'travel', 'feeling', 'work', 'mine')),
  mode text not null default 'card'
    check (mode in ('card', 'quiz', 'spell')),
  updated_at timestamptz not null default now()
);

create table if not exists public.custom_words (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  client_id text not null,
  en text not null,
  ko text not null,
  pos text not null default '내 단어',
  example text not null default '',
  ko_example text not null default '',
  created_at timestamptz not null default now(),
  unique (user_id, client_id)
);

create table if not exists public.known_words (
  user_id uuid not null references auth.users(id) on delete cascade,
  word_id text not null,
  known_at timestamptz not null default now(),
  primary key (user_id, word_id)
);

alter table public.conversations enable row level security;
alter table public.messages enable row level security;
alter table public.study_settings enable row level security;
alter table public.custom_words enable row level security;
alter table public.known_words enable row level security;

drop policy if exists conversations_all on public.conversations;
drop policy if exists messages_all on public.messages;

drop policy if exists conversations_owner on public.conversations;
create policy conversations_owner on public.conversations
  for all
  to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

drop policy if exists messages_owner on public.messages;
create policy messages_owner on public.messages
  for all
  to authenticated
  using (
    exists (
      select 1 from public.conversations
      where conversations.id = messages.conversation_id
        and conversations.user_id = auth.uid()
    )
  )
  with check (
    exists (
      select 1 from public.conversations
      where conversations.id = messages.conversation_id
        and conversations.user_id = auth.uid()
    )
  );

drop policy if exists study_settings_owner on public.study_settings;
create policy study_settings_owner on public.study_settings
  for all
  to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

drop policy if exists custom_words_owner on public.custom_words;
create policy custom_words_owner on public.custom_words
  for all
  to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());

drop policy if exists known_words_owner on public.known_words;
create policy known_words_owner on public.known_words
  for all
  to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid());
