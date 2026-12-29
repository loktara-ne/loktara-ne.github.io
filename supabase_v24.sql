-- =====================================================================
--  LOKTARA — version 24 : « Où trouver ? » ouvert au public, sans compte
--  À exécuter une fois dans Supabase > SQL Editor > New query > Run
--  (peut être relancé sans risque).
--
--  Le public peut LIRE l'annuaire, rien d'autre. Il ne voit pas : les fiches
--  masquées, les notes entre soignants (« infos »), les prix, les signalements,
--  ni le numéro d'un cabinet ajouté par un soignant sans source publique.
--  La table reste fermée : seule cette fonction est ouverte.
-- =====================================================================
create or replace function public.annu_public() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('peut', false, 'entrees', coalesce((
    select jsonb_agg(jsonb_build_object('id', e.id, 'type', e.type, 'nom', e.nom, 'secteur', e.secteur, 'ville', e.ville,
      'quartier', e.quartier, 'tel', case when e.type = 'consultation' and e.source is null then null else e.tel end,
      'horaires', e.horaires, 'offres', e.offres, 'specialites', to_jsonb(e.specialites),
      'confirme_le', e.confirme_le, 'nb_confirm', e.nb_confirm, 'lat', e.lat, 'lng', e.lng, 'source', e.source) order by e.nom)
    from (select * from public.annuaire where not masque order by confirme_le desc limit 3000) e), '[]'::jsonb)) $$;

revoke all on function public.annu_public() from public;
grant execute on function public.annu_public() to anon, authenticated;

-- Vérification : « ouvert au public » = true, « table fermée au public » = true
select 'ouvert au public' as controle, has_function_privilege('anon', 'public.annu_public()', 'execute')::text as resultat
union all select 'table fermée au public', (not has_table_privilege('anon', 'public.annuaire', 'select'))::text
union all select 'lieux visibles', jsonb_array_length(public.annu_public()->'entrees')::text;
