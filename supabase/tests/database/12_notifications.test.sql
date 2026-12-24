-- Who is told about what, and only once (0123).
begin;
\ir _helpers.psql
select plan(27);
select tests.person('buyer', tests.role('T Buyer', array['project:read', 'procurement.order:read', 'procurement.order:issue', 'procurement.order:update', 'procurement.receipt:create']));
select tests.person('first', tests.role('T First'));
select tests.person('second', tests.role('T Second'));
select tests.person('other', tests.role('T Other', array['project:read']));
select tests.stages('order', array[(select role_id from public.profiles where id = tests.uid('first')),
                                   (select role_id from public.profiles where id = tests.uid('second'))]);
create temp table t (k text primary key, v uuid);
grant all on t to authenticated;
create function pg_temp.v(p text) returns uuid language sql stable as $$ select v from t where k = p $$;
-- Someone's notifications of a kind: unread ones, oldest first.
create function pg_temp.got(p text, p_kind text) returns text language sql stable security definer as $$
  select coalesce(string_agg(title, ' | ' order by created_at, title), '') from public.notifications
  where user_id = tests.uid(p) and kind = p_kind and read_at is null $$;
delete from public.procurement_po_counter where only_row;
insert into t values ('project', tests.project('Tower A')), ('vendor', tests.vendor());
insert into t values ('line', tests.budget_line(pg_temp.v('project'), 100));
insert into t values ('il', tests.intent_line(pg_temp.v('project'), pg_temp.v('line'), 3));
set constraints all immediate; set constraints all deferred;
delete from public.notifications where true;

-- ── Approvals ────────────────────────────────────────────────────────────────
insert into t values ('po', tests.draft_po('buyer', pg_temp.v('il'), pg_temp.v('vendor')));
set constraints all immediate; set constraints all deferred;
select is(pg_temp.got('first', 'approval'), 'Needs your approval: Purchase order · PO-001', 'the first approver is told once, though the approval restarted for each line');
select is(pg_temp.got('second', 'approval'), '', 'the second is not told yet');
select is((select count(*)::int from public.notifications where user_id = tests.uid('buyer')), 0, 'nor is the buyer told of their own request');

select tests.approve('order', pg_temp.v('po'), array['first']);
set constraints all immediate; set constraints all deferred;
select is(pg_temp.got('first', 'approval'), '', 'once given, it leaves the first approver''s bell');
select is(pg_temp.got('second', 'approval'), 'Needs your approval: Purchase order · PO-001', 'and reaches the second');
select tests.approve('order', pg_temp.v('po'), array['second']);
set constraints all immediate; set constraints all deferred;
select is(pg_temp.got('buyer', 'result'), 'Approved: Purchase order · PO-001', 'the buyer hears it is approved');
select is(pg_temp.got('second', 'approval'), '', 'and nothing is left waiting');

-- Changing it again within minutes shows in the bell without another pop-up.
select tests.login('buyer');
select public.set_order_line_gst(tests.order_line(pg_temp.v('po')), 5);
select tests.logout();
set constraints all immediate; set constraints all deferred;
select is((select pushed_at is not null from public.notifications where user_id = tests.uid('first') and kind = 'approval' and read_at is null), true, 'a quick second round does not pop up again');

select tests.login('first');
select public.approval_decide(tests.request('order', pg_temp.v('po')), false, 'Too dear');
select tests.logout();
set constraints all immediate; set constraints all deferred;
select is((select title || ' / ' || body from public.notifications where user_id = tests.uid('buyer') and title like 'Refused%'),
          'Refused: Purchase order · PO-001 / By First: Too dear', 'a refusal comes with its reason');

-- ── The morning reminder ─────────────────────────────────────────────────────
select tests.login('buyer');
select public.set_order_line_gst(tests.order_line(pg_temp.v('po')), 18);
select tests.logout();
select public.remind_waiting_approvals();
select public.remind_waiting_approvals();
select is(pg_temp.got('first', 'reminder'), '1 approval is waiting for you', 'the reminder comes once a day');
select is(pg_temp.got('second', 'reminder'), '', 'only to whoever it waits for');

-- ── Released, and goods received ─────────────────────────────────────────────
update public.procurement_intents set raised_by = tests.uid('other') where id = tests.intent_of(pg_temp.v('il'));
select tests.approve('order', pg_temp.v('po'), array['first', 'second']);
set constraints all immediate; set constraints all deferred;
select tests.login('buyer');
select public.release_order(pg_temp.v('po'));
select tests.logout();
select is(pg_temp.got('other', 'order'), 'PO-001 released', 'who asked for the items hears the PO is released');
select is(pg_temp.got('buyer', 'order'), '', 'the buyer who released it does not');
select tests.login('buyer');
select public.start_amendment(pg_temp.v('po'), 'x');
select public.cancel_amendment(pg_temp.v('po'));
select tests.logout();
set constraints all immediate; set constraints all deferred;
select is(pg_temp.got('other', 'order'), 'PO-001 released', 'undoing an amendment is not a release');
select is((select count(*)::int from public.notifications where user_id = tests.uid('buyer') and title like 'Approved%'), 2, 'nor an approval');
insert into public.procurement_receipts (order_id, received_on, recorded_by) values (pg_temp.v('po'), current_date, tests.uid('other'));
select is(pg_temp.got('buyer', 'order'), 'Goods received: PO-001', 'the buyer hears the goods arrived');

-- ── Tasks ────────────────────────────────────────────────────────────────────
insert into public.tasks (id, department_id, title, assignee_id, created_by)
select gen_random_uuid(), d.id, 'Call the vendor', tests.uid('other'), tests.uid('buyer') from public.departments d where d.key = 'procurement';
select is(pg_temp.got('other', 'task'), 'Task for you: Call the vendor', 'a task tells the person it is given to');
update public.tasks set status = 'in_progress' where title = 'Call the vendor';
select is(pg_temp.got('other', 'task'), 'Task for you: Call the vendor', 'but not each time it changes');

-- ── Questions ────────────────────────────────────────────────────────────────
insert into public.department_leads (department_id, user_id) select id, tests.uid('second') from public.departments where key = 'finance';
insert into t select 'rfi', gen_random_uuid();
insert into public.rfis (id, project_id, to_department_id, subject, raised_by)
select pg_temp.v('rfi'), pg_temp.v('project'), d.id, 'Which bank?', tests.uid('buyer') from public.departments d where d.key = 'finance';
insert into public.rfi_messages (rfi_id, author_id, body) values (pg_temp.v('rfi'), tests.uid('buyer'), 'For the advance');
select is(pg_temp.got('second', 'question'), 'Question for you: Which bank?', 'a question reaches the asked department''s lead when nobody holds the role, once');
insert into public.rfi_messages (rfi_id, author_id, body, is_answer) values (pg_temp.v('rfi'), tests.uid('second'), 'HDFC', true);
select is(pg_temp.got('buyer', 'question'), 'Answered: Which bank?', 'and the answer comes back');

-- ── Privacy and pop-ups ──────────────────────────────────────────────────────
insert into t select 'note', id from public.notifications where user_id = tests.uid('buyer') and kind = 'question';
select tests.login('other');
select is((select count(*)::int from public.notifications where user_id <> tests.uid('other')), 0, 'nobody sees another person''s notifications');
select is(public.open_notification(pg_temp.v('note')), null, 'or opens them');
select is((select count(*)::int from public.push_settings), 0, 'or reads the sending keys');
select throws_ok($$select public.save_push_subscription('https://example.com/x', 'a', 'b')$$, '23514', null, 'pop-ups only go to a browser''s own service');
select lives_ok($$select public.save_push_subscription('https://fcm.googleapis.com/fcm/send/abc', 'a', 'b')$$, 'a real one is saved');
select throws_ok('select * from public.claim_push_batch()', '42501', null, 'only the website takes the unsent ones');
select tests.logout();
update public.notifications set pushed_at = now() where pushed_at is null;
update public.notifications set pushed_at = null, read_at = null where user_id = tests.uid('other') and kind = 'task';
select is((select string_agg(title, ',') from public.claim_push_batch()), 'Task for you: Call the vendor', 'and it gets each one once');
select * from finish();
rollback;
