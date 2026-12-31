-- =====================================================================
--  LOKTARA : accès libre pour démarrer (v33)
--  À coller une seule fois dans Supabase, SQL Editor, puis Run. Peut être relancé sans risque.
--
--  * Tant que l'accès est libre, un nom d'utilisateur suffit : ni e-mail,
--    ni mot de passe, ni carte. Ce nom reste sur le téléphone, la base ne le reçoit pas.
--  * L'administrateur referme l'accès quand il veut (écran Administration) :
--    le compte et la carte redeviennent alors obligatoires, sans nouveau script.
--  * Aucune donnée n'est effacée. Les comptes existants ne changent pas.
--
--  À régler aussi dans Supabase, Authentication :
--    1. Sign In / Providers : activer « Allow anonymous sign-ins »
--    2. Rate Limits : anonymous sign-ins à 1000 par heure
-- =====================================================================

-- ---------- 1. L'interrupteur ----------
create table if not exists public.reglages (
  cle    text primary key,
  valeur text not null,
  le     timestamptz not null default now());
alter table public.reglages enable row level security;            -- aucune politique : accès par fonctions
revoke all on public.reglages from anon, authenticated;
insert into public.reglages(cle, valeur) values ('acces_libre', 'oui'), ('acces_ouvert_le', '') on conflict (cle) do nothing;

create or replace function public.acces_libre() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select valeur = 'oui' from public.reglages where cle = 'acces_libre'), false) $$;

create or replace function public.reglage_acces() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('libre', public.acces_libre()) $$;

-- Administrateur : lire (p_libre null) ou changer le réglage
create or replace function public.admin_acces_libre(p_libre boolean default null) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Réservé à l''administrateur'; end if;
  if p_libre is not null then
    insert into public.reglages(cle, valeur) values ('acces_libre', case when p_libre then 'oui' else 'non' end)
      on conflict (cle) do update set valeur = excluded.valeur, le = now();
  end if;
  return jsonb_build_object('libre', public.acces_libre(),
    'invites', (select count(*) from auth.users where is_anonymous),
    'semaine', (select count(*) from auth.users where is_anonymous and coalesce(last_sign_in_at, created_at) > now() - interval '7 days'));
end $$;

-- ---------- 2. Une session sans compte ne crée aucun profil ----------
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  prof text := coalesce(nullif(new.raw_user_meta_data->>'profession', ''), 'etudiant');
  sp   text := nullif(new.raw_user_meta_data->>'specialite', '');
begin
  if coalesce(new.is_anonymous, false) or new.email is null then return new; end if;
  if prof = 'pediatre' then prof := 'specialiste'; sp := coalesce(sp, 'pediatrie'); end if;
  if prof not in ('resident', 'specialiste') then sp := null; end if;
  insert into public.profiles (id, nom, prenom, email, tel, profession, specialite)
  values (new.id,
          coalesce(new.raw_user_meta_data->>'nom', ''),
          coalesce(new.raw_user_meta_data->>'prenom', ''),
          new.email,
          new.raw_user_meta_data->>'tel',
          prof, sp);
  return new;
end; $$;

-- ---------- 3. Qui a accès ? ----------
-- Accès libre : toute session, sauf un compte suspendu par l'administrateur
create or replace function public.soignant_ok() returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and (
    public.is_admin()
    or exists(select 1 from public.avis_acces a where a.user_id = auth.uid() and a.statut = 'actif')
    or ((public.acces_libre() or exists(select 1 from public.acces_ancien c where c.user_id = auth.uid()))
        and not exists(select 1 from public.avis_acces a where a.user_id = auth.uid() and a.statut = 'suspendu'))) $$;

create or replace function public.soignant_verifie() returns boolean
language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and (
    public.is_admin()
    or exists(select 1 from public.avis_acces a where a.user_id = auth.uid() and a.statut = 'actif')
    or exists(select 1 from public.acces_ancien c where c.user_id = auth.uid())) $$;

-- Lire (fiches, questions, lieux) : ouvert dès l'arrivée, même avant la session
create or replace function public.lecture_ok() returns boolean
language sql stable security definer set search_path = public as $$
  select case when auth.uid() is null then public.acces_libre() else public.soignant_ok() end $$;

create or replace function public.soignant_etat() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('ok', public.soignant_ok(), 'statut', coalesce(a.statut, 'aucun'), 'motif', a.motif, 'demande_le', a.demande_le,
     'libre', public.acces_libre(),
     'attente', case when public.is_admin() then (select count(*) from public.avis_acces x where x.statut = 'attente') end)
    from (select auth.uid() as id) m left join public.avis_acces a on a.user_id = m.id where m.id is not null $$;

create or replace function public.avis_groupe() returns text
language sql stable security definer set search_path = public as $$
  select coalesce(
    (select a.groupe from public.avis_acces a join public.profiles p on p.id = a.user_id
      where a.user_id = auth.uid() and a.statut = 'actif' and a.groupe = p.profession
        and a.specialite is not distinct from p.specialite),
    (select 'generaliste' from public.acces_ancien c where c.user_id = auth.uid()
        and not exists(select 1 from public.avis_acces a where a.user_id = auth.uid() and a.statut in ('suspendu', 'refuse'))),
    (select 'generaliste' where auth.uid() is not null and public.acces_libre()
        and not exists(select 1 from public.avis_acces a where a.user_id = auth.uid() and a.statut = 'suspendu'))) $$;

create or replace function public.avis_mon_acces() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('profession', coalesce(p.profession, 'generaliste'), 'specialite', p.specialite, 'statut', coalesce(a.statut, 'aucun'),
     'groupe', a.groupe, 'actif', public.avis_groupe() is not null, 'repondant', public.avis_repondant(),
     'motif', a.motif, 'demande_le', a.demande_le, 'decide_le', a.decide_le, 'carte', a.carte is not null)
    from (select auth.uid() as id) m left join public.profiles p on p.id = m.id left join public.avis_acces a on a.user_id = m.id
   where m.id is not null $$;

-- ---------- 4. Fiches et protocoles ----------
drop policy if exists "contenus_lecture_connectes" on public.contenus;
drop policy if exists "contenus_lecture_soignants" on public.contenus;
create policy "contenus_lecture_soignants" on public.contenus
  for select to anon, authenticated using ((select public.lecture_ok()));
grant select on public.contenus to anon, authenticated;

-- ---------- 5. Questions, demandes et lieux : lecture ----------
create or replace function public.avis_pour_moi(a public.avis) returns boolean
language sql stable security definer set search_path = public as $$
  select case when auth.uid() is null then public.acces_libre() else public.avis_groupe() is not null end
     and public.avis_visible(a) and (a.ouvert or a.specialite is not distinct from public.avis_repondant()) $$;
revoke all on function public.avis_pour_moi(public.avis) from public, anon, authenticated;

create or replace function public.avis_liste() returns jsonb
language plpgsql security definer set search_path = public as $$
declare sp text := public.avis_repondant();
begin
  if not public.lecture_ok() or (auth.uid() is not null and public.avis_groupe() is null) then raise exception 'Accès à l''option Avis non autorisé'; end if;
  perform public.avis_purge();
  return coalesce((select jsonb_agg(public.avis_json(a::public.avis) order by (a.specialite is not distinct from sp and sp is not null) desc, a.cree_le desc)
    from (select * from public.avis v where public.avis_pour_moi(v)
          order by (v.specialite is not distinct from sp and sp is not null) desc, v.cree_le desc limit 150) a), '[]'::jsonb);
end $$;

create or replace function public.avis_photo_lire(p_id text, p_ticket text default null) returns text
language plpgsql stable security definer set search_path = public as $$
declare f public.avis_photos; a public.avis;
begin
  if not public.lecture_ok() then raise exception 'Connexion nécessaire'; end if;
  select * into f from public.avis_photos where id = p_id;
  if not found then raise exception 'Photo effacée'; end if;
  select * into a from public.avis where id = f.avis_id;
  if (p_ticket is not null and a.ticket_hash = public.avis_h(p_ticket))
     or public.avis_pour_moi(a) then return f.image; end if;
  raise exception 'Photo réservée aux soignants';
end $$;

create or replace function public.dem_liste() returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not public.lecture_ok() then raise exception 'Réservé aux soignants vérifiés'; end if;
  delete from public.demandes where cree_le < now() - interval '15 days';
  delete from public.avis_quota where jour < current_date - 2;
  return coalesce((select jsonb_agg(public.dem_json(d) order by d.cree_le desc)
    from (select * from public.demandes d where (not d.masque or public.is_admin()) and d.cree_le > now() - interval '7 days'
          order by d.cree_le desc limit 80) d), '[]'::jsonb);
end $$;

-- Les numéros personnels des médecins restent réservés aux téléphones entrés dans l'application
create or replace function public.annu_liste() returns jsonb
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.lecture_ok() then raise exception 'Réservé aux soignants vérifiés'; end if;
  return jsonb_build_object('peut', public.annu_peut(), 'entrees',
    coalesce((select jsonb_agg(public.annu_json(e) order by e.confirme_le desc)
      from (select * from public.annuaire e where (not e.masque and (e.type <> 'medecin' or (public.soignant_ok() and
              /* numéros donnés avant l'ouverture : le médecin avait accepté pour les seuls soignants vérifiés */
              (e.cree_le >= (select le from public.reglages where cle = 'acces_ouvert_le') or public.soignant_verifie())))) or public.is_admin()
            order by e.confirme_le desc limit 3000) e), '[]'::jsonb));
end $$;

-- ---------- 6. Dossier transmis : l'expéditeur sans compte est « un confrère » ----------
create or replace function public.trf_lire(p_id text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare t transferts; n text;
begin
  if not public.soignant_ok() then raise exception 'Réservé aux soignants vérifiés'; end if;
  select * into t from transferts where id = p_id and expire_le > now() for update;
  if not found then raise exception 'Ce dossier n''est plus disponible : il a expiré ou il a été annulé'; end if;
  if t.de <> auth.uid() then
    if t.ouvert_par is not null and t.ouvert_par <> auth.uid() then
      raise exception 'Ce dossier a déjà été ouvert par un autre soignant. Demandez un nouvel envoi.'; end if;
    if t.ouvert_le is null then
      update transferts set ouvert_par = auth.uid(), ouvert_le = now() where id = p_id;
    end if;
  end if;
  select nullif(trim(coalesce(prenom, '') || ' ' || coalesce(nom, '')), '') into n from profiles where id = t.de;
  return jsonb_build_object('contenu', t.contenu, 'cree', t.cree_le, 'expire', t.expire_le, 'de', n, 'moi', t.de = auth.uid());
end $$;

-- ---------- 7. Une session sans compte n'écrit que des questions et des réponses ----------
-- Dossiers, notes et documents d'un invité restent sur son téléphone. Il ne lit pas non plus les scores des inscrits.
create or replace function public.est_invite() returns boolean
language sql stable set search_path = public as $$
  select coalesce((nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'is_anonymous')::boolean, false) $$;
do $$ declare t text; begin
  foreach t in array array['public.examens', 'public.evc', 'public.patients', 'public.consultations', 'public.observations', 'public.notes', 'public.avis_hist', 'public.coffre',
      'public.presentations', 'public.publications', 'public.theses', 'public.carnet', 'public.cames', 'public.entrainement', 'storage.objects'] loop
    if to_regclass(t) is not null then
      execute format('drop policy if exists "pas_sans_compte" on %s', t);
      execute format('create policy "pas_sans_compte" on %s as restrictive for all to authenticated using (not (select public.est_invite())) with check (not (select public.est_invite()))', t);
    end if;
  end loop;
end $$;

-- ---------- 8. Droits ----------
do $$ declare f text; begin
  foreach f in array array['avis_mon_acces()', 'soignant_etat()', 'soignant_ok()', 'trf_lire(text)', 'admin_acces_libre(boolean)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
  foreach f in array array['reglage_acces()', 'lecture_ok()', 'est_invite()', 'avis_liste()', 'avis_photo_lire(text,text)', 'dem_liste()', 'annu_liste()'] loop
    execute 'revoke all on function public.' || f || ' from public';
    execute 'grant execute on function public.' || f || ' to anon, authenticated';
  end loop;
  foreach f in array array['acces_libre()', 'soignant_verifie()', 'handle_new_user()'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
  end loop;
end $$;

-- Vérification : doit afficher « true, true, true, true »
select public.acces_libre() as acces_libre,
       has_function_privilege('anon', 'public.avis_liste()', 'execute')
         and not has_function_privilege('anon', 'public.avis_publier(text,jsonb,text,text)', 'execute')
         and not has_function_privilege('anon', 'public.admin_acces_libre(boolean)', 'execute') as lecture_ouverte_ecriture_protegee,
       (select count(*) = 1 from pg_policies where schemaname = 'public' and tablename = 'contenus' and cmd = 'SELECT') as fiches_ouvertes,
       (select count(*) >= 10 from pg_policies where policyname = 'pas_sans_compte') as dossiers_proteges;
