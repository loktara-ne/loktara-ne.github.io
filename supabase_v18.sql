-- =====================================================================
--  LOKTARA — version 18 : nouvelles spécialités Ophtalmologie, Gynécologie-obstétrique
--  et Anatomie et cytologie pathologiques
--  À exécuter une fois dans Supabase > SQL Editor > New query > Run
--  (après supabase_v17.sql ; peut être relancé sans risque)
-- =====================================================================

-- ---------- 1. Liste des spécialités acceptées ----------
create or replace function public.specialite_ok(s text) returns boolean
language sql immutable as $$
  select s in ('pediatrie','infectiologie','nephrologie','pneumologie','cardiologie','traumatologie',
               'chirurgie','hematologie','medecine_interne','anesthesie','urgences',
               'rhumatologie','radiologie','neurologie',
               'ophtalmologie','gyneco_obstetrique','anatomopathologie') $$;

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
                       'rhumatologie','radiologie','neurologie',
                       'ophtalmologie','gyneco_obstetrique','anatomopathologie']::text[]);

-- Vérification : doit afficher « true » trois fois
select public.specialite_ok('ophtalmologie') as ophtalmologie_ok,
       public.specialite_ok('gyneco_obstetrique') as gyneco_ok,
       public.specialite_ok('anatomopathologie') as anapath_ok;
