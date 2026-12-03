-- =====================================================================
--  LOKTARA — version 14 : l'administrateur peut changer le profil
--  (profession et spécialité) d'un utilisateur
--  À exécuter une fois dans Supabase > SQL Editor > New query > Run
--  (après supabase_v13.sql ; peut être relancé sans risque)
-- =====================================================================

create or replace function public.admin_changer_profil(p_user uuid, p_profession text, p_specialite text)
returns jsonb
language plpgsql security definer set search_path = public as $$
declare sp text := nullif(trim(coalesce(p_specialite, '')), '');
begin
  if not public.is_admin() then raise exception 'Réservé à l''administrateur'; end if;
  if p_profession not in ('etudiant', 'resident', 'generaliste', 'specialiste') then
    raise exception 'Profession invalide';
  end if;
  if p_profession in ('resident', 'specialiste') then
    if sp is null or not coalesce(public.specialite_ok(sp), false) then
      raise exception 'Choisissez une spécialité valide';
    end if;
  else
    sp := null;
  end if;
  update public.profiles set profession = p_profession, specialite = sp where id = p_user;
  if not found then raise exception 'Utilisateur introuvable'; end if;
  -- l'accès aux avis suit le nouveau profil : la décision de l'administrateur vaut validation
  update public.avis_acces set groupe = p_profession, specialite = sp where user_id = p_user;
  return jsonb_build_object('id', p_user, 'profession', p_profession, 'specialite', sp);
end $$;

revoke all on function public.admin_changer_profil(uuid, text, text) from public, anon;
grant execute on function public.admin_changer_profil(uuid, text, text) to authenticated;

-- Vérification : doit afficher 1
select count(*) as fonction_installee from pg_proc where proname = 'admin_changer_profil';
