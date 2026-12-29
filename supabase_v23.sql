-- =====================================================================
--  LOKTARA — version 23 : application unique, « Mes patients » pour tous
--  À exécuter une fois dans Supabase > SQL Editor > New query > Run
--  (peut être relancé sans risque). Seule l'ancienne limite « pas pour les
--  étudiants » disparaît : chacun ne voit toujours que SES patients.
-- =====================================================================
create or replace function public.suivi_patients_ok() returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.profiles where id = auth.uid()) $$;
