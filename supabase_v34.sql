-- =====================================================================
--  LOKTARA : le spécialiste est prévenu en premier (v34)
--  À coller une seule fois dans Supabase, SQL Editor, puis Run. Peut être relancé sans risque.
--
--  * Tant que l'accès est libre, la spécialité indiquée à l'entrée suffit :
--    le téléphone du cardiologue sonne quand on cherche un avis en cardiologie.
--  * Les autres soignants reçoivent ensuite la question sans bruit : elle ne
--    reste pas sans réponse si aucun spécialiste n'est disponible.
--  * Sept spécialités ajoutées : psychiatrie, ORL, urologie, gastro-entérologie,
--    cancérologie, neurochirurgie, odontologie.
--  * Anonymat inchangé : la base garde l'adresse d'envoi du téléphone et sa
--    spécialité, jamais le nom d'utilisateur ni le compte.
--  À exécuter après supabase_v33.sql. Rien n'est effacé.
-- =====================================================================

-- ---------- 1. Spécialités ----------
create or replace function public.specialite_ok(s text) returns boolean
language sql immutable as $$
  select s in ('pediatrie','infectiologie','nephrologie','pneumologie','cardiologie','traumatologie',
               'chirurgie','hematologie','medecine_interne','anesthesie','urgences',
               'rhumatologie','radiologie','neurologie',
               'ophtalmologie','gyneco_obstetrique','anatomopathologie',
               'mpr','dermatologie','chirurgie_viscerale',
               'endocrinologie','sante_publique',
               'psychiatrie','orl','urologie','gastroenterologie','oncologie','neurochirurgie','odontologie') $$;

create or replace function public.push_spec_label(k text) returns text
language sql immutable as $$
  select case k when 'pediatrie' then 'pédiatrie' when 'infectiologie' then 'infectiologie' when 'nephrologie' then 'néphrologie'
    when 'pneumologie' then 'pneumologie' when 'cardiologie' then 'cardiologie' when 'traumatologie' then 'traumatologie-orthopédie'
    when 'chirurgie' then 'chirurgie' when 'hematologie' then 'hématologie' when 'medecine_interne' then 'médecine interne'
    when 'anesthesie' then 'anesthésie-réanimation' when 'urgences' then 'médecine d''urgence' when 'rhumatologie' then 'rhumatologie'
    when 'radiologie' then 'radiologie' when 'neurologie' then 'neurologie' when 'ophtalmologie' then 'ophtalmologie'
    when 'gyneco_obstetrique' then 'gynécologie-obstétrique' when 'anatomopathologie' then 'anatomie pathologique'
    when 'mpr' then 'médecine physique et réadaptation' when 'dermatologie' then 'dermatologie'
    when 'chirurgie_viscerale' then 'chirurgie viscérale' when 'endocrinologie' then 'endocrinologie' when 'sante_publique' then 'santé publique'
    when 'psychiatrie' then 'psychiatrie' when 'orl' then 'ORL' when 'urologie' then 'urologie' when 'gastroenterologie' then 'gastro-entérologie'
    when 'oncologie' then 'cancérologie' when 'neurochirurgie' then 'neurochirurgie' when 'odontologie' then 'odontologie'
    else coalesce(k, '') end $$;

-- ---------- 2. Le téléphone dit quelle spécialité il suit ----------
-- Une spécialité vérifiée passe toujours avant une spécialité déclarée.
-- Accès refermé par l'administrateur : seule la spécialité vérifiée compte.
drop function if exists public.push_abonner(jsonb, boolean, boolean, boolean);
create or replace function public.push_abonner(p_sub jsonb, p_avis boolean, p_annu boolean, p_tous boolean default true, p_specialite text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare ep text := p_sub->>'endpoint'; k1 text := p_sub->'keys'->>'p256dh'; k2 text := p_sub->'keys'->>'auth';
  sp text := public.avis_repondant();
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  if ep is null or ep !~ '^https://' or k1 is null or k2 is null then raise exception 'Abonnement invalide'; end if;
  if sp is null and public.acces_libre() and public.avis_groupe() is not null and coalesce(public.specialite_ok(p_specialite), false) then sp := p_specialite; end if;
  insert into public.push_abos(endpoint, p256dh, auth, specialite, avis, annu, tous, maj_le)
  values (left(ep, 800), k1, k2, sp, coalesce(p_avis, true), coalesce(p_annu, false), coalesce(p_tous, true) and public.avis_groupe() is not null, now())
  on conflict (endpoint) do update set p256dh = excluded.p256dh, auth = excluded.auth, specialite = excluded.specialite,
    avis = excluded.avis, annu = excluded.annu, tous = excluded.tous, maj_le = now();
  return jsonb_build_object('ok', true, 'specialite', sp);
end $$;

-- ---------- 3. D'abord le spécialiste, avec sonnerie ; puis les autres, sans bruit ----------
create or replace function public.push_t_avis() returns trigger
language plpgsql security definer set search_path = public as $$
declare prio boolean;
begin
  prio := new.specialite is not null and exists(select 1 from public.push_abos s where s.avis and s.specialite = new.specialite);
  if prio then
    insert into public.push_file(sorte, filtre, titre, corps, url, tag)
    values ('avis', jsonb_build_object('sp', new.specialite, 'exclure', new.ticket_hash), 'On demande votre avis',
            'Un confrère souhaite l''avis d''un spécialiste en ' || public.push_spec_label(new.specialite), '#avis-' || new.id, 'avis-' || new.id);
  end if;
  -- « sauf » : les téléphones déjà prévenus avec sonnerie ne reçoivent pas la même question deux fois
  insert into public.push_file(sorte, filtre, titre, corps, url, tag)
  values ('tous', jsonb_build_object('exclure', new.ticket_hash) || case when prio then jsonb_build_object('sauf', new.specialite) else '{}'::jsonb end,
          'Question d''un confrère',
          case when new.specialite is null then 'Tous les soignants peuvent répondre'
               else 'Avis souhaité en ' || public.push_spec_label(new.specialite) || '. Votre réponse compte aussi' end,
          '#avis-' || new.id, 'avis-tous');
  if prio then perform public.push_reveil(); end if;
  return null;
end $$;

create or replace function public.push_srv_lot() returns jsonb
language plpgsql security definer set search_path = public as $$
declare f record; out jsonb := '[]'::jsonb; subs jsonb;
begin
  delete from public.push_tickets where cree_le < now() - interval '15 days';
  delete from public.push_abos where maj_le < now() - interval '90 days';
  delete from public.push_file where cree_le < now() - interval '1 day';
  for f in select * from public.push_file p
     -- le message aux autres attend que le téléphone du demandeur se soit signalé, pour ne pas le prévenir lui-même
     where not (p.sorte = 'tous' and p.filtre ? 'sauf' and p.cree_le > now() - interval '4 seconds'
                and not exists(select 1 from public.push_tickets t where t.ticket_hash = p.filtre->>'exclure'))
     order by p.id limit 40 for update skip locked loop
    if f.sorte in ('avis', 'tous') then
      select coalesce(jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth)), '[]') into subs
        from public.push_abos s
       where (case when f.sorte = 'avis' then s.avis and s.specialite = f.filtre->>'sp'
                   else s.tous and not (s.avis and s.specialite is not null and s.specialite is not distinct from f.filtre->>'sauf') end)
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
revoke all on function public.push_abonner(jsonb,boolean,boolean,boolean,text) from public, anon;
grant execute on function public.push_abonner(jsonb,boolean,boolean,boolean,text) to authenticated;
revoke all on function public.push_t_avis() from public, anon, authenticated;
revoke all on function public.push_srv_lot() from public, anon, authenticated;
grant execute on function public.push_srv_lot() to service_role;

-- Vérification : doit afficher « true, true, true », puis le nombre de téléphones abonnés
select public.specialite_ok('orl') and public.specialite_ok('cardiologie') as specialites,
       has_function_privilege('authenticated', 'public.push_abonner(jsonb,boolean,boolean,boolean,text)', 'execute')
         and not has_function_privilege('anon', 'public.push_abonner(jsonb,boolean,boolean,boolean,text)', 'execute') as abonnement_protege,
       not has_function_privilege('authenticated', 'public.push_srv_lot()', 'execute') as envoi_protege,
       (select count(*) from public.push_abos) as telephones_abonnes;
