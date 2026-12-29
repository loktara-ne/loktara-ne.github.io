-- =====================================================================
--  LOKTARA — version 16 : nouvelle spécialité Neurologie (neurologie)
--  À exécuter une fois dans Supabase > SQL Editor > New query > Run
--  (après supabase_v15.sql ; peut être relancé sans risque)
-- =====================================================================

-- ---------- 1. Liste des spécialités acceptées ----------
create or replace function public.specialite_ok(s text) returns boolean
language sql immutable as $$
  select s in ('pediatrie','infectiologie','nephrologie','pneumologie','cardiologie','traumatologie',
               'chirurgie','hematologie','medecine_interne','anesthesie','urgences',
               'rhumatologie','radiologie','neurologie') $$;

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
                       'rhumatologie','radiologie','neurologie']::text[]);

-- Vérification : doit afficher « true »
select public.specialite_ok('neurologie') as neurologie_ok;
