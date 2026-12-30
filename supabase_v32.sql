-- =====================================================================
--  LOKTARA : avis ouverts à tous les soignants (v32)
--  À coller une seule fois dans Supabase, SQL Editor, puis Run. Peut être relancé sans risque.
--
--  * Une question se pose sans choisir de spécialité. Tous les soignants
--    dont l'accès est validé la voient et peuvent y répondre.
--  * Le demandeur peut souhaiter l'avis d'un spécialiste : les téléphones de
--    cette spécialité reçoivent une alerte. Les autres voient la question
--    en ouvrant l'application, et peuvent répondre aussi.
--  * Question sans spécialiste précisé, ou aucun téléphone abonné dans la
--    spécialité : notification discrète, sans bruit, à ceux qui l'acceptent.
--  * Anonymat inchangé : aucun nom, ni compte, ni téléphone relié à un avis.
-- =====================================================================

-- ---------- 1. La spécialité devient facultative ----------
alter table public.avis alter column specialite drop not null;
alter table public.avis drop constraint if exists avis_specialite_check;
alter table public.avis add constraint avis_specialite_check check (specialite is null or public.specialite_ok(specialite));

-- Les questions déjà posées gardent leur règle : visibles par la seule spécialité choisie
do $$ begin
  if not exists(select 1 from information_schema.columns where table_schema = 'public' and table_name = 'avis' and column_name = 'ouvert') then
    alter table public.avis add column ouvert boolean not null default false;
    alter table public.avis alter column ouvert set default true;
  end if;
end $$;
create or replace function public.avis_pour_moi(a public.avis) returns boolean
language sql stable security definer set search_path = public as $$
  select public.avis_groupe() is not null and public.avis_visible(a) and (a.ouvert or a.specialite is not distinct from public.avis_repondant()) $$;
revoke all on function public.avis_pour_moi(public.avis) from public, anon, authenticated;

create or replace function public.avis_publier(p_id text, p_contenu jsonb, p_ticket text, p_specialite text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare g text := public.avis_groupe(); n int; a public.avis; sp text := nullif(btrim(coalesce(p_specialite, '')), '');
begin
  if g is null then raise exception 'Accès à l''option Avis non autorisé'; end if;
  if sp is not null and not coalesce(public.specialite_ok(sp), false) then raise exception 'Spécialité inconnue'; end if;
  if length(coalesce(p_ticket, '')) < 32 then raise exception 'Ticket invalide'; end if;
  if jsonb_typeof(p_contenu) <> 'object' then raise exception 'Contenu invalide'; end if;
  if p_contenu::text ~* '[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}' then raise exception 'Adresse e-mail interdite dans un avis (anonymat)'; end if;
  insert into public.avis_quota(user_id, jour, n_avis) values (auth.uid(), current_date, 1)
    on conflict (user_id, jour) do update set n_avis = avis_quota.n_avis + 1 returning n_avis into n;
  if n > 20 then raise exception 'Limite de 20 demandes par jour atteinte'; end if;
  perform public.avis_purge();
  insert into public.avis(id, groupe, specialite, ticket_hash, contenu)
    values (p_id, g, sp, public.avis_h(p_ticket), p_contenu) returning * into a;
  return public.avis_json(a);
end $$;

-- ---------- 2. Tous les soignants validés voient et répondent ----------
-- Les questions qui souhaitent ma spécialité viennent d'abord
create or replace function public.avis_liste() returns jsonb
language plpgsql security definer set search_path = public as $$
declare sp text := public.avis_repondant();
begin
  if public.avis_groupe() is null then raise exception 'Accès à l''option Avis non autorisé'; end if;
  perform public.avis_purge();
  return coalesce((select jsonb_agg(public.avis_json(a::public.avis) order by (a.specialite is not distinct from sp and sp is not null) desc, a.cree_le desc)
    from (select * from public.avis v where public.avis_pour_moi(v)
          order by (v.specialite is not distinct from sp and sp is not null) desc, v.cree_le desc limit 150) a), '[]'::jsonb);
end $$;

-- « role » dit au demandeur si la réponse vient de la spécialité souhaitée ; jamais autre chose sur le répondant
create or replace function public.avis_repondre(p_id text, p_avis text, p_contenu jsonb, p_ticket text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare g text := public.avis_groupe(); sp text := public.avis_repondant(); n int; a public.avis; th text := public.avis_h(p_ticket); dem boolean;
begin
  if length(coalesce(p_ticket, '')) < 32 then raise exception 'Ticket invalide'; end if;
  select * into a from public.avis where id = p_avis for update;
  if a.id is null then raise exception 'Avis introuvable ou expiré'; end if;
  dem := (a.ticket_hash = th);
  if auth.uid() is null or (not dem and not public.avis_pour_moi(a)) then
    raise exception 'Avis introuvable ou expiré'; end if;
  if jsonb_typeof(p_contenu) <> 'object' then raise exception 'Contenu invalide'; end if;
  if p_contenu::text ~* '[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}' then raise exception 'Adresse e-mail interdite (anonymat)'; end if;
  insert into public.avis_quota(user_id, jour, n_rep) values (auth.uid(), current_date, 1)
    on conflict (user_id, jour) do update set n_rep = avis_quota.n_rep + 1 returning n_rep into n;
  if n > 200 then raise exception 'Limite de réponses du jour atteinte'; end if;
  insert into public.avis_reponses(id, avis_id, ticket_hash, par_demandeur, role, contenu)
    values (p_id, p_avis, th, dem,
      case when dem then 'demandeur' when a.specialite is not null and sp is not distinct from a.specialite then g else 'generaliste' end, p_contenu);
  update public.avis set nb_rep = nb_rep + (case when dem then 0 else 1 end), derniere_rep = now()
   where id = p_avis returning * into a;
  return public.avis_json(a);
end $$;

create or replace function public.avis_photo_lire(p_id text, p_ticket text default null) returns text
language plpgsql stable security definer set search_path = public as $$
declare f public.avis_photos; a public.avis;
begin
  if auth.uid() is null then raise exception 'Connexion nécessaire'; end if;
  select * into f from public.avis_photos where id = p_id;
  if not found then raise exception 'Photo effacée'; end if;
  select * into a from public.avis where id = f.avis_id;
  if (p_ticket is not null and a.ticket_hash = public.avis_h(p_ticket))
     or public.avis_pour_moi(a) then return f.image; end if;
  raise exception 'Photo réservée aux soignants vérifiés';
end $$;

-- ---------- 3. Notifications ----------
alter table public.push_abos add column if not exists tous boolean not null default true;
alter table public.push_file drop constraint if exists push_file_sorte_check;
alter table public.push_file add constraint push_file_sorte_check check (sorte in ('avis', 'tous', 'ticket', 'annu'));

-- L'étiquette « avis-tous » dit au téléphone d'afficher sans bruit et de regrouper
create or replace function public.push_t_avis() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.specialite is not null and exists(select 1 from public.push_abos s where s.avis and s.specialite = new.specialite) then
    insert into public.push_file(sorte, filtre, titre, corps, url, tag)
    values ('avis', jsonb_build_object('sp', new.specialite, 'exclure', new.ticket_hash), 'On demande votre avis',
            'Un confrère souhaite l''avis d''un spécialiste en ' || public.push_spec_label(new.specialite), '#avis-' || new.id, 'avis-' || new.id);
    perform public.push_reveil();
  else
    -- envoyée quand le téléphone du demandeur s'est signalé, pour ne pas la recevoir soi-même
    insert into public.push_file(sorte, filtre, titre, corps, url, tag)
    values ('tous', jsonb_build_object('exclure', new.ticket_hash), 'Question d''un confrère',
            case when new.specialite is null then 'Tous les soignants peuvent répondre' else 'Avis souhaité en ' || public.push_spec_label(new.specialite) end,
            '#avis-' || new.id, 'avis-tous');
  end if;
  return null;
end $$;

create or replace function public.push_t_reponse() returns trigger
language plpgsql security definer set search_path = public as $$
declare a public.avis; ts text[];
begin
  select * into a from public.avis where id = new.avis_id;
  if a.id is null then return null; end if;
  if new.par_demandeur then
    select coalesce(array_agg(distinct r.ticket_hash), '{}') into ts from public.avis_reponses r
     where r.avis_id = a.id and not r.par_demandeur;
    if cardinality(ts) = 0 then return null; end if;
    insert into public.push_file(sorte, filtre, titre, corps, url, tag)
    values ('ticket', jsonb_build_object('t', to_jsonb(ts)), 'Le demandeur a ajouté une précision',
            'Sur une question à laquelle vous avez répondu', '#avis-' || a.id, 'avis-' || a.id);
  else
    insert into public.push_file(sorte, filtre, titre, corps, url, tag)
    values ('ticket', jsonb_build_object('t', jsonb_build_array(a.ticket_hash)), 'Nouvelle réponse à votre question',
            case when a.specialite is not null and new.role in ('specialiste', 'resident')
                 then 'Un spécialiste en ' || public.push_spec_label(a.specialite) || ' vous a répondu' else 'Un confrère vous a répondu' end,
            '#avis-' || a.id, 'avis-' || a.id);
  end if;
  perform public.push_reveil();
  return null;
end $$;

drop function if exists public.push_abonner(jsonb, boolean, boolean);
create or replace function public.push_abonner(p_sub jsonb, p_avis boolean, p_annu boolean, p_tous boolean default true) returns jsonb
language plpgsql security definer set search_path = public as $$
declare ep text := p_sub->>'endpoint'; k1 text := p_sub->'keys'->>'p256dh'; k2 text := p_sub->'keys'->>'auth';
  sp text := public.avis_repondant();
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  if ep is null or ep !~ '^https://' or k1 is null or k2 is null then raise exception 'Abonnement invalide'; end if;
  insert into public.push_abos(endpoint, p256dh, auth, specialite, avis, annu, tous, maj_le)
  values (left(ep, 800), k1, k2, sp, coalesce(p_avis, true), coalesce(p_annu, false), coalesce(p_tous, true) and public.avis_groupe() is not null, now())
  on conflict (endpoint) do update set p256dh = excluded.p256dh, auth = excluded.auth, specialite = excluded.specialite,
    avis = excluded.avis, annu = excluded.annu, tous = excluded.tous, maj_le = now();
  return jsonb_build_object('ok', true, 'specialite', sp);
end $$;

create or replace function public.push_srv_lot() returns jsonb
language plpgsql security definer set search_path = public as $$
declare f record; out jsonb := '[]'::jsonb; subs jsonb;
begin
  delete from public.push_tickets where cree_le < now() - interval '15 days';
  delete from public.push_abos where maj_le < now() - interval '90 days';
  delete from public.push_file where cree_le < now() - interval '1 day';
  for f in select * from public.push_file order by id limit 40 for update skip locked loop
    if f.sorte in ('avis', 'tous') then
      select coalesce(jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)), '[]') into subs
        from public.push_abos s
       where (case when f.sorte = 'avis' then s.avis and s.specialite = f.filtre->>'sp' else s.tous end)
         and not exists(select 1 from public.push_tickets t where t.endpoint = s.endpoint and t.ticket_hash = f.filtre->>'exclure');
    elsif f.sorte = 'ticket' then
      select coalesce(jsonb_agg(distinct jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)), '[]') into subs
        from public.push_abos s join public.push_tickets t on t.endpoint = s.endpoint
       where t.ticket_hash in (select jsonb_array_elements_text(f.filtre->'t'));
    else
      select coalesce(jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)), '[]') into subs
        from public.push_abos s where s.annu;
    end if;
    if jsonb_array_length(subs) > 0 then
      out := out || jsonb_build_array(jsonb_build_object('t', f.titre, 'b', f.corps, 'u', f.url, 'g', f.tag, 'subs', subs));
    end if;
    delete from public.push_file where id = f.id;
  end loop;
  return out;
end $$;

-- ---------- 4. Droits ----------
do $$ declare f text; begin
  foreach f in array array['avis_liste()', 'avis_publier(text,jsonb,text,text)', 'avis_repondre(text,text,jsonb,text)', 'avis_photo_lire(text,text)', 'push_abonner(jsonb,boolean,boolean,boolean)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
  foreach f in array array['push_t_avis()', 'push_t_reponse()'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
  end loop;
  revoke all on function public.push_srv_lot() from public, anon, authenticated;
  grant execute on function public.push_srv_lot() to service_role;
end $$;
notify pgrst, 'reload schema';

-- Vérification : « avis_ouverts » et « envoi_installe » doivent afficher true.
-- Si « envoi_installe » affiche false, la fonction loktara-push reste à installer.
select (select is_nullable = 'YES' from information_schema.columns where table_schema = 'public' and table_name = 'avis' and column_name = 'specialite')
         and has_function_privilege('authenticated', 'public.push_abonner(jsonb,boolean,boolean,boolean)', 'execute')
         and not has_function_privilege('anon', 'public.avis_liste()', 'execute') as avis_ouverts,
       (select vapid_pub is not null and fn_url is not null from public.push_config where id = 1) as envoi_installe,
       (select count(*) from public.push_abos) as telephones_abonnes,
       exists(select 1 from pg_extension where extname = 'pg_net') as envoi_immediat;
