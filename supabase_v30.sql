-- Loktara : répertoire des numéros (v30)
-- À coller une seule fois dans Supabase, SQL Editor, puis Run. Peut être relancé sans risque.
-- Quand un soignant répond à une demande avec un numéro (médecin ou structure), le numéro rejoint « Où trouver ».
-- Le suivant qui cherche la même chose le voit tout de suite, même des mois après.
--
-- ANONYMAT : une fiche née d'une réponse ne garde aucun auteur.
-- MÉDECINS : visibles des soignants vérifiés seulement, jamais du public, avec l'accord du médecin ;
-- un seul signalement « Ce médecin ne veut plus y figurer » suffit pour les retirer.

alter table public.annuaire drop constraint if exists annuaire_type_check;
alter table public.annuaire add constraint annuaire_type_check
  check (type in ('imagerie', 'laboratoire', 'consultation', 'pharmacie', 'hopital', 'clinique',
                  'centre', 'maternite', 'dentiste', 'special', 'medecin'));
alter table public.annuaire add column if not exists mots text check (mots is null or length(mots) <= 600);
alter table public.annuaire add column if not exists donne_le timestamptz;

CREATE OR REPLACE FUNCTION public.annu_json(e annuaire)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object('id', e.id, 'type', e.type, 'nom', e.nom, 'secteur', e.secteur, 'ville', e.ville,
    'quartier', e.quartier, 'tel', e.tel, 'horaires', e.horaires, 'offres', e.offres, 'specialites', to_jsonb(e.specialites),
    'prix', e.prix, 'infos', e.infos, 'cree_le', e.cree_le, 'maj_le', e.maj_le, 'confirme_le', e.confirme_le,
    'nb_confirm', e.nb_confirm, 'nb_signal', e.nb_signal, 'masque', e.masque,
    'lat', e.lat, 'lng', e.lng, 'source', e.source, 'mots', e.mots, 'donne_le', e.donne_le,
    'confirme_par_moi', exists(select 1 from public.annuaire_votes v where v.entree = e.id and v.user_id = auth.uid()
                               and v.sorte = 'ok' and v.le > now() - interval '7 days'),
    'signale_par_moi', exists(select 1 from public.annuaire_votes v where v.entree = e.id and v.user_id = auth.uid() and v.sorte = 'signal')) $function$;

-- Partie publique : jamais les médecins
CREATE OR REPLACE FUNCTION public.annu_public()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object('peut', false, 'entrees', coalesce((
    select jsonb_agg(jsonb_build_object('id', e.id, 'type', e.type, 'nom', e.nom, 'secteur', e.secteur, 'ville', e.ville,
      'quartier', e.quartier, 'tel', case when e.type = 'consultation' and e.source is null then null else e.tel end,
      'horaires', e.horaires, 'offres', e.offres, 'specialites', to_jsonb(e.specialites),
      'confirme_le', e.confirme_le, 'nb_confirm', e.nb_confirm, 'lat', e.lat, 'lng', e.lng, 'source', e.source) order by e.nom)
    from (select * from public.annuaire where not masque and type <> 'medecin' order by confirme_le desc limit 3000) e), '[]'::jsonb)) $function$;

-- Comptes non vérifiés : pas les médecins
CREATE OR REPLACE FUNCTION public.annu_liste()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  return jsonb_build_object('peut', public.annu_peut(), 'entrees',
    coalesce((select jsonb_agg(public.annu_json(e) order by e.confirme_le desc)
      from (select * from public.annuaire e where (not e.masque and (e.type <> 'medecin' or public.soignant_ok())) or public.is_admin()
            order by e.confirme_le desc limit 3000) e), '[]'::jsonb));
end $function$;

CREATE OR REPLACE FUNCTION public.annu_enregistrer(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare e public.annuaire; n int; sps text[]; vid uuid; deja boolean;
  t text := nullif(btrim(p->>'type'), ''); nm text := nullif(btrim(p->>'nom'), ''); vi text := nullif(btrim(p->>'ville'), '');
  la double precision := public.annu_num(p->>'lat'); lo double precision := public.annu_num(p->>'lng');
begin
  if not public.annu_peut() then raise exception 'Seuls les soignants dont l''accès est validé peuvent compléter l''annuaire'; end if;
  if jsonb_typeof(p) <> 'object' then raise exception 'Fiche invalide'; end if;
  if t is null or nm is null or vi is null then raise exception 'Type, nom et ville sont obligatoires'; end if;
  if t = 'medecin' then
    if length(regexp_replace(coalesce(p->>'tel', ''), '\D', '', 'g')) < 8 then raise exception 'Indiquez le numéro professionnel du médecin'; end if;
    if coalesce(p->>'accord', '') <> 'oui' then raise exception 'Confirmez que ce médecin accepte que les soignants aient son numéro'; end if;
  end if;
  if la is null or lo is null or la not between -90 and 90 or lo not between -180 and 180 then la := null; lo := null; end if;
  insert into public.avis_quota(user_id, jour, n_annu) values (auth.uid(), current_date, 1)
    on conflict (user_id, jour) do update set n_annu = avis_quota.n_annu + 1 returning n_annu into n;
  if n > 40 then raise exception 'Limite de 40 enregistrements par jour atteinte'; end if;
  select coalesce(array_agg(distinct x), '{}') into sps
    from jsonb_array_elements_text(case when jsonb_typeof(p->'specialites') = 'array' then p->'specialites' else '[]'::jsonb end) x
   where public.specialite_ok(x);
  if p ? 'id' and nullif(p->>'id', '') is not null then
    vid := (p->>'id')::uuid;
    update public.annuaire set type = t, nom = left(nm, 120), secteur = nullif(p->>'secteur', ''), ville = left(vi, 60),
      quartier = left(nullif(btrim(p->>'quartier'), ''), 80), tel = left(nullif(btrim(p->>'tel'), ''), 40),
      horaires = left(nullif(btrim(p->>'horaires'), ''), 160), offres = left(coalesce(btrim(p->>'offres'), ''), 1500),
      specialites = sps, prix = left(nullif(btrim(p->>'prix'), ''), 300), infos = left(nullif(btrim(p->>'infos'), ''), 500),
      lat = coalesce(la, case when p ? 'lat' then null else lat end), lng = coalesce(lo, case when p ? 'lng' then null else lng end),
      maj_le = now(), confirme_le = now(), nb_signal = 0
     where id = vid and (not masque or public.is_admin()) returning * into e;
    if e.id is null then raise exception 'Fiche introuvable'; end if;
    delete from public.annuaire_votes where entree = vid and sorte = 'signal';
    select exists(select 1 from public.annuaire_votes where entree = vid and user_id = auth.uid() and sorte = 'ok') into deja;
    if not deja then update public.annuaire set nb_confirm = nb_confirm + 1 where id = vid returning * into e; end if;
  else
    insert into public.annuaire(type, nom, secteur, ville, quartier, tel, horaires, offres, specialites, prix, infos, lat, lng, cree_par)
    values (t, left(nm, 120), nullif(p->>'secteur', ''), left(vi, 60), left(nullif(btrim(p->>'quartier'), ''), 80),
      left(nullif(btrim(p->>'tel'), ''), 40), left(nullif(btrim(p->>'horaires'), ''), 160), left(coalesce(btrim(p->>'offres'), ''), 1500),
      sps, left(nullif(btrim(p->>'prix'), ''), 300), left(nullif(btrim(p->>'infos'), ''), 500), la, lo, auth.uid())
    returning * into e;
  end if;
  insert into public.annuaire_votes(entree, user_id, sorte) values (e.id, auth.uid(), 'ok')
    on conflict (entree, user_id, sorte) do update set le = now();
  return public.annu_json(e);
end $function$;

CREATE OR REPLACE FUNCTION public.annu_signaler(p_id uuid, p_motif text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare e public.annuaire;
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  select * into e from public.annuaire where id = p_id and not masque for update;
  if e.id is null or (e.type = 'medecin' and not public.soignant_ok()) then raise exception 'Fiche introuvable'; end if;
  insert into public.annuaire_votes(entree, user_id, sorte, motif) values (p_id, auth.uid(), 'signal', left(p_motif, 200))
    on conflict (entree, user_id, sorte) do nothing;
  if found then
    update public.annuaire set nb_signal = nb_signal + 1, masque = (nb_signal + 1 >= 3 or (type = 'medecin' and p_motif like 'Ce médecin ne veut plus%')) where id = p_id returning * into e;
  end if;
  return public.annu_json(e);
end $function$;

-- Les mots de la question sont gardés avec la fiche : la même question, posée autrement, la retrouvera
create or replace function public.annu_mots(p_avant text, p_texte text) returns text
language sql immutable set search_path = public as $$
  select left(string_agg(w, ' '), 600) from (
    select w from (
      select w, min(o) o from regexp_split_to_table(lower(translate(coalesce(p_avant, '') || ' ' || coalesce(p_texte, ''),
        'àâäáãçéèêëîïíìôöóòõùûüúñÀÂÄÁÃÇÉÈÊËÎÏÍÌÔÖÓÒÕÙÛÜÚÑ', 'aaaaaceeeeiiiiooooouuuunaaaaaceeeeiiiiooooouuuun')), '[^a-z]+') with ordinality t(w, o)
       where length(w) between 3 and 30 group by w) x order by o limit 60) y $$;

-- Répondre en donnant un numéro. Sans auteur : ni la réponse ni la fiche ne disent qui l'a écrit.
create or replace function public.dem_numero(p_id text, p_demande text, p_texte text, p_fiche jsonb, p_ticket text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare d public.demandes; e public.annuaire; sps text[];
  t text := btrim(coalesce(p_fiche->>'type', '')); nm text := left(btrim(coalesce(p_fiche->>'nom', '')), 120);
  tl text := left(btrim(coalesce(p_fiche->>'tel', '')), 40); vi text := left(btrim(coalesce(p_fiche->>'ville', '')), 60);
  qu text := left(nullif(btrim(p_fiche->>'quartier'), ''), 80); ch text;
begin
  if not public.soignant_ok() then raise exception 'Réservé aux soignants vérifiés'; end if;
  select * into d from public.demandes where id = p_demande;
  if d.id is null or d.masque or d.cree_le <= now() - interval '7 days' then raise exception 'Demande introuvable ou expirée'; end if;
  if t not in ('imagerie', 'laboratoire', 'consultation', 'pharmacie', 'hopital', 'clinique', 'centre', 'maternite', 'dentiste', 'special', 'medecin') then
    raise exception 'Choisissez un médecin ou un type de structure'; end if;
  if length(nm) < 2 then raise exception 'Écrivez le nom'; end if;
  ch := right(regexp_replace(split_part(tl, '/', 1), '\D', '', 'g'), 8);
  if length(ch) < 8 then raise exception 'Écrivez un numéro complet'; end if;
  if length(vi) < 2 then vi := d.ville; end if;
  if (nm || ' ' || coalesce(qu, '')) ~* '(@|https?://|www\.)' then raise exception 'Ni adresse e-mail ni lien'; end if;
  if t = 'medecin' and coalesce(p_fiche->>'accord', '') <> 'oui' then
    raise exception 'Confirmez que ce médecin accepte que les soignants aient son numéro'; end if;
  select coalesce(array_agg(distinct x), '{}') into sps
    from jsonb_array_elements_text(case when jsonb_typeof(p_fiche->'specialites') = 'array' then p_fiche->'specialites' else '[]'::jsonb end) x
   where public.specialite_ok(x);
  -- déjà connu ? même numéro, ou même nom dans la même ville sans numéro
  select * into e from public.annuaire a where not a.masque
     and (exists(select 1 from regexp_split_to_table(coalesce(a.tel, ''), '/') n where right(regexp_replace(n, '\D', '', 'g'), 8) = ch)
          or (lower(btrim(a.nom)) = lower(nm) and lower(a.ville) = lower(vi)))
     and (a.type = 'medecin') = (t = 'medecin')
   order by (lower(btrim(a.nom)) = lower(nm)) desc limit 1 for update;
  if e.id is not null then
    update public.annuaire set mots = public.annu_mots(mots, d.texte), donne_le = now(), confirme_le = now(),
      specialites = (select coalesce(array_agg(distinct s), '{}') from unnest(specialites || sps) s),
      quartier = coalesce(quartier, qu),
      tel = case when tel is null then tl
                 when position(ch in regexp_replace(tel, '\D', '', 'g')) > 0 then tel
                 when length(tel || ' / ' || tl) <= 40 then tel || ' / ' || tl else tel end
     where id = e.id returning * into e;
  else
    insert into public.annuaire(type, nom, ville, quartier, tel, specialites, source, mots, donne_le, cree_par)
    values (t, nm, vi, qu, tl, sps, case when t in ('medecin', 'consultation') then null else 'Donné par un soignant (' || to_char(now(), 'MM/YYYY') || ')' end,
      public.annu_mots(null, d.texte), now(), null) returning * into e;
  end if;
  return jsonb_build_object('demande', public.dem_repondre(p_id, p_demande, coalesce(p_texte, ''), e.id, p_ticket), 'fiche', public.annu_json(e));
end $$;

-- Répondre en choisissant un lieu déjà connu : la question lui est aussi rattachée
create or replace function public.dem_t_lieu() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if new.lieu is not null and not new.par_demandeur then
    update public.annuaire a set mots = public.annu_mots(a.mots, d.texte), donne_le = now() from public.demandes d where a.id = new.lieu and d.id = new.demande_id;
  end if;
  return null;
end $$;
drop trigger if exists dem_lieu on public.demandes_reponses;
create trigger dem_lieu after insert on public.demandes_reponses for each row execute function public.dem_t_lieu();

-- Les réponses encore présentes qui citent déjà un lieu rejoignent le répertoire
update public.annuaire a set mots = public.annu_mots(a.mots, x.t), donne_le = coalesce(a.donne_le, x.le)
  from (select r.lieu, string_agg(d.texte, ' ') t, max(r.cree_le) le from public.demandes_reponses r join public.demandes d on d.id = r.demande_id
         where r.lieu is not null and not r.par_demandeur and not r.masque group by r.lieu) x where a.id = x.lieu;

do $$ declare f text; begin
  foreach f in array array['dem_numero(text,text,text,jsonb,text)', 'annu_enregistrer(jsonb)', 'annu_signaler(uuid,text)', 'annu_liste()'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
  foreach f in array array['annu_json(public.annuaire)', 'annu_mots(text,text)', 'dem_t_lieu()'] loop
    execute 'revoke all on function public.' || f || ' from public, anon, authenticated';
  end loop;
  execute 'grant execute on function public.annu_public() to anon, authenticated';
end $$;

-- Vérification : doit afficher « true, true, true »
select exists(select 1 from information_schema.columns where table_name = 'annuaire' and column_name = 'mots') as repertoire_ok,
       position('medecin' in pg_get_functiondef('public.annu_public()'::regprocedure)) > 0 as medecins_caches_au_public,
       has_function_privilege('authenticated', 'public.dem_numero(text,text,text,jsonb,text)', 'execute')
         and not has_function_privilege('anon', 'public.dem_numero(text,text,text,jsonb,text)', 'execute') as fonctions_ok;
