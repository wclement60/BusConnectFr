-- Bus Connect — Blog public (catégories, articles, commentaires)
-- À exécuter dans le SQL Editor Supabase.

-- Catégories
create table if not exists public.blog_categories (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  slug text not null unique,
  description text not null default '',
  sort_order int not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

-- Articles
create table if not exists public.blog_posts (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  title text not null,
  excerpt text not null default '',
  content text not null default '',
  cover_image_url text null,
  category_id uuid null references public.blog_categories (id) on delete set null,
  -- Lien optionnel vers un réseau GTFS (ex. AXO, 60OM…)
  network_id text null,
  network_name text null,
  author_id uuid null references public.users (id) on delete set null,
  status text not null default 'draft' check (status in ('draft', 'published')),
  published_at timestamptz null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create index if not exists blog_posts_status_published_idx
  on public.blog_posts (status, published_at desc nulls last);

create index if not exists blog_posts_category_idx
  on public.blog_posts (category_id);

create index if not exists blog_posts_network_idx
  on public.blog_posts (network_id)
  where network_id is not null;

-- Commentaires (connexion requise côté app)
create table if not exists public.blog_comments (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.blog_posts (id) on delete cascade,
  user_id uuid not null references public.users (id) on delete cascade,
  body text not null,
  author_first_name text null,
  author_avatar_url text null,
  created_at timestamptz not null default now(),
  constraint blog_comments_body_len check (char_length(body) between 1 and 1000)
);

create index if not exists blog_comments_post_idx
  on public.blog_comments (post_id, created_at);

-- updated_at auto
create or replace function public.blog_posts_set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists blog_posts_updated_at on public.blog_posts;
create trigger blog_posts_updated_at
  before update on public.blog_posts
  for each row execute function public.blog_posts_set_updated_at();

alter table public.blog_categories enable row level security;
alter table public.blog_posts enable row level security;
alter table public.blog_comments enable row level security;

-- Lecture publique catégories actives
drop policy if exists "blog_categories_public_read" on public.blog_categories;
create policy "blog_categories_public_read"
  on public.blog_categories for select
  to anon, authenticated
  using (is_active = true);

-- Admin: gestion catégories
drop policy if exists "blog_categories_admin_all" on public.blog_categories;
create policy "blog_categories_admin_all"
  on public.blog_categories for all
  to authenticated
  using (public.user_has_admin_access(auth.uid()))
  with check (public.user_has_admin_access(auth.uid()));

-- Lecture publique articles publiés
drop policy if exists "blog_posts_public_read" on public.blog_posts;
create policy "blog_posts_public_read"
  on public.blog_posts for select
  to anon, authenticated
  using (status = 'published');

-- Admin: lecture/écriture de tous les articles (draft inclus)
drop policy if exists "blog_posts_admin_all" on public.blog_posts;
create policy "blog_posts_admin_all"
  on public.blog_posts for all
  to authenticated
  using (public.user_has_admin_access(auth.uid()))
  with check (public.user_has_admin_access(auth.uid()));

-- Commentaires visibles sur articles publiés
drop policy if exists "blog_comments_public_read" on public.blog_comments;
create policy "blog_comments_public_read"
  on public.blog_comments for select
  to anon, authenticated
  using (
    exists (
      select 1 from public.blog_posts p
      where p.id = post_id and p.status = 'published'
    )
  );

-- Insertion: utilisateur connecté uniquement, pour soi
drop policy if exists "blog_comments_auth_insert" on public.blog_comments;
create policy "blog_comments_auth_insert"
  on public.blog_comments for insert
  to authenticated
  with check (
    auth.uid() = user_id
    and exists (
      select 1 from public.blog_posts p
      where p.id = post_id and p.status = 'published'
    )
  );

-- Auteur peut supprimer son commentaire ; admin aussi
drop policy if exists "blog_comments_delete_own_or_admin" on public.blog_comments;
create policy "blog_comments_delete_own_or_admin"
  on public.blog_comments for delete
  to authenticated
  using (
    auth.uid() = user_id
    or public.user_has_admin_access(auth.uid())
  );

-- Catégories de départ
insert into public.blog_categories (name, slug, description, sort_order)
values
  ('Actualités', 'actualites', 'Nouveautés Bus Connect et infos transport.', 10),
  ('Réseaux', 'reseaux', 'Focus sur un réseau, une ville, une mise à jour GTFS.', 20),
  ('Guides', 'guides', 'Astuces pour bien utiliser l’appli et les horaires.', 30),
  ('Coulisses', 'coulisses', 'Derrière le projet : équipe, choices produit, technique.', 40)
on conflict (slug) do nothing;

-- Permission admin (si la table permissions existe déjà)
insert into public.permissions (code, name, description, category)
select
  'admin.blog.manage',
  'Gérer le blog',
  'Créer, modifier et publier les articles du blog.',
  'Communication'
where exists (
  select 1 from information_schema.tables
  where table_schema = 'public' and table_name = 'permissions'
)
and not exists (
  select 1 from public.permissions where code = 'admin.blog.manage'
);

-- Article de démarrage (pour news sitemap / Google Actualités)
insert into public.blog_posts (
  slug, title, excerpt, content, category_id, status, published_at
)
select
  'bienvenue-sur-le-blog-bus-connect',
  'Bienvenue sur le blog Bus Connect',
  'On lance l’espace actualités Bus Connect : réseaux, guides et coulisses de l’appli.',
  '<p>Bienvenue sur le blog Bus Connect. Ici, on publie les nouveautés de l’appli, les focus réseaux et les coulisses du projet.</p><p>Les commentaires sont ouverts aux comptes connectés.</p>',
  c.id,
  'published',
  now()
from public.blog_categories c
where c.slug = 'actualites'
  and not exists (
    select 1 from public.blog_posts p
    where p.slug = 'bienvenue-sur-le-blog-bus-connect'
  )
limit 1;

-- Images articles (Storage public)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'blog-images',
  'blog-images',
  true,
  4194304,
  array['image/jpeg', 'image/png', 'image/webp', 'image/gif']
)
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "blog_images_public_read" on storage.objects;
create policy "blog_images_public_read"
  on storage.objects for select
  to anon, authenticated
  using (bucket_id = 'blog-images');

drop policy if exists "blog_images_admin_insert" on storage.objects;
create policy "blog_images_admin_insert"
  on storage.objects for insert
  to authenticated
  with check (
    bucket_id = 'blog-images'
    and public.user_has_admin_access(auth.uid())
  );

drop policy if exists "blog_images_admin_update" on storage.objects;
create policy "blog_images_admin_update"
  on storage.objects for update
  to authenticated
  using (
    bucket_id = 'blog-images'
    and public.user_has_admin_access(auth.uid())
  )
  with check (
    bucket_id = 'blog-images'
    and public.user_has_admin_access(auth.uid())
  );

drop policy if exists "blog_images_admin_delete" on storage.objects;
create policy "blog_images_admin_delete"
  on storage.objects for delete
  to authenticated
  using (
    bucket_id = 'blog-images'
    and public.user_has_admin_access(auth.uid())
  );
