-- Petty cash is filed by Directors only; everyone files personal expenses, with a bill (0118).
begin;
\ir _helpers.psql
select plan(9);
select tests.person('director', tests.role('T Director', array['pettycash.file:create']));
select tests.person('admin', tests.role('T Admin', array['*:read', '*:create', '*:update']));
select tests.person('staff', tests.role('T Staff'));
select tests.person('checker', tests.role('T Checker'));
select tests.stages('pettycash', array[(select role_id from public.profiles where id = tests.uid('checker'))]);
create function pg_temp.file(p_kind text, p_file text default null) returns text language sql as $$
  select format('select public.create_pettycash(null, null, %L, 100, ''Taxi'', current_date, %L)', p_kind, p_file) $$;

select tests.login('staff');
select throws_like(pg_temp.file('reimbursement'), 'Only Directors%', 'an employee cannot file petty cash');
select throws_like(pg_temp.file('float'), 'Only Directors%', 'nor a cash float');
select throws_like(pg_temp.file('expense'), 'Attach the bill%', 'a personal expense needs its bill');
select lives_ok(pg_temp.file('expense', 'bill.pdf'), 'and is taken with one');
select throws_like(pg_temp.file('gift'), 'Choose what kind%', 'other kinds are refused');
select tests.login('admin');
select throws_like(pg_temp.file('reimbursement'), 'Only Directors%', 'full access does not stand in for the Director tick');
select tests.login('director');
select lives_ok(pg_temp.file('reimbursement'), 'a Director files petty cash');
select lives_ok(pg_temp.file('expense', 'bill.pdf'), 'and personal expenses too');
select tests.login('checker');
select is((select array_agg(f ->> 'value' order by f ->> 'value') from public.my_waiting_approvals() w, jsonb_array_elements(w.details -> 'fields') f
           where f ->> 'label' = 'Type'),
          array['Personal expense', 'Personal expense', 'Petty cash, reimbursement'], 'both reach the same approver, who sees which is which');
select tests.logout();
select * from finish();
rollback;
