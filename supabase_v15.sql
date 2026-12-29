-- =====================================================================
--  LOKTARA — version 15 : deux nouvelles spécialités
--  Rhumatologie (rhumatologie) et Radiologie et imagerie médicale (radiologie)
--  À exécuter une fois dans Supabase > SQL Editor > New query > Run
--  (après supabase_v14.sql ; peut être relancé sans risque)
-- =====================================================================

-- ---------- 1. Liste des spécialités acceptées ----------
-- Utilisée par les profils, l'accès aux avis, les demandes d'avis et le changement de profil par l'administrateur.
create or replace function public.specialite_ok(s text) returns boolean
language sql immutable as $$
  select s in ('pediatrie','infectiologie','nephrologie','pneumologie','cardiologie','traumatologie',
               'chirurgie','hematologie','medecine_interne','anesthesie','urgences',
               'rhumatologie','radiologie') $$;

-- ---------- 2. « Où trouver ? » : spécialités proposées par un établissement ----------
do $$ declare c text; begin
  for c in select conname from pg_constraint
            where conrelid = 'public.annuaire'::regclass and contype = 'c'
              and pg_get_constraintdef(oid) ilike '%specialites%' loop
    execute format('alter table public.annuaire drop constraint %I', c);
  end loop; end $$;
alter table public.annuaire add constraint annuaire_specialites_check check (
  specialites <@ array['pediatrie','infectiologie','nephrologie','pneumologie','cardiologie','traumatologie',
                       'chirurgie','hematologie','medecine_interne','anesthesie','urgences',
                       'rhumatologie','radiologie']::text[]);

-- Vérification : doit afficher deux fois « true »
select public.specialite_ok('rhumatologie') as rhumatologie_ok, public.specialite_ok('radiologie') as radiologie_ok;
