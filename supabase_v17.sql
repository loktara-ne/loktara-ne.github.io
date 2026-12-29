-- =====================================================================
--  LOKTARA — version 17 : « Mes patients » ouvert aux résidents
--  À exécuter une fois dans Supabase > SQL Editor > New query > Run
--  (après supabase_v16.sql ; peut être relancé sans risque)
--  Chaque médecin ne voit que SES patients et SES consultations (inchangé).
-- =====================================================================

-- ---------- 1. Qui peut tenir des dossiers patients ----------
create or replace function public.suivi_patients_ok() returns boolean
language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.profiles
                where id = auth.uid()
                  and (profession in ('resident', 'generaliste', 'specialiste') or is_admin)) $$;

-- ---------- 2. Règles d'accès des tables patients et consultations ----------
do $$ declare t text; p text; begin
  foreach t in array array['patients', 'consultations'] loop
    for p in select policyname from pg_policies where schemaname = 'public' and tablename = t loop
      execute format('drop policy %I on public.%I', p, t);
    end loop;
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for all
                      using (auth.uid() = user_id and public.suivi_patients_ok())
                      with check (auth.uid() = user_id and public.suivi_patients_ok())',
                   t || '_proprietaire', t);
  end loop;
end $$;

-- Vérification : doit afficher 2 lignes (une par table), propriétaire uniquement
select tablename, policyname, cmd from pg_policies
where schemaname = 'public' and tablename in ('patients', 'consultations');
