-- Loktara : « Où trouver » réservé aux soignants (v31)
-- À coller une seule fois dans Supabase, SQL Editor, puis Run. Peut être relancé sans risque.
-- Sans compte, l'application n'ouvre plus que les pharmacies de garde. Ce script ferme aussi
-- l'annuaire côté serveur : ni les visiteurs, ni les comptes non vérifiés ne peuvent le lire.
-- Aucune donnée n'est effacée.

revoke all on function public.annu_public() from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.annu_liste()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.uid() is null then raise exception 'Connexion requise'; end if;
  if not public.soignant_ok() then raise exception 'Réservé aux soignants vérifiés'; end if;
  return jsonb_build_object('peut', public.annu_peut(), 'entrees',
    coalesce((select jsonb_agg(public.annu_json(e) order by e.confirme_le desc)
      from (select * from public.annuaire e where (not e.masque and (e.type <> 'medecin' or public.soignant_ok())) or public.is_admin()
            order by e.confirme_le desc limit 3000) e), '[]'::jsonb));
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
  if not public.soignant_ok() then raise exception 'Réservé aux soignants vérifiés'; end if;
  select * into e from public.annuaire where id = p_id and not masque for update;
  if e.id is null or (e.type = 'medecin' and not public.soignant_ok()) then raise exception 'Fiche introuvable'; end if;
  insert into public.annuaire_votes(entree, user_id, sorte, motif) values (p_id, auth.uid(), 'signal', left(p_motif, 200))
    on conflict (entree, user_id, sorte) do nothing;
  if found then
    update public.annuaire set nb_signal = nb_signal + 1, masque = (nb_signal + 1 >= 3 or (type = 'medecin' and p_motif like 'Ce médecin ne veut plus%')) where id = p_id returning * into e;
  end if;
  return public.annu_json(e);
end $function$;

revoke all on function public.annu_liste() from public, anon;
revoke all on function public.annu_signaler(uuid, text) from public, anon;
grant execute on function public.annu_liste() to authenticated;
grant execute on function public.annu_signaler(uuid, text) to authenticated;

-- Vérification : doit afficher « true, true »
select not has_function_privilege('anon', 'public.annu_public()', 'execute')
         and not has_function_privilege('authenticated', 'public.annu_public()', 'execute') as annuaire_ferme_au_public,
       position('soignant_ok' in pg_get_functiondef('public.annu_liste()'::regprocedure)) > 0
         and has_function_privilege('authenticated', 'public.annu_liste()', 'execute') as reserve_aux_soignants;
