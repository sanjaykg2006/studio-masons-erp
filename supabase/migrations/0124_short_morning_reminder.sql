-- Studio-Masons ERP — the morning reminder names three items, then says how many more.
-- Run AFTER 0123_notifications.sql. A long list was cut off in the middle of a word.
create or replace function public.remind_waiting_approvals()
returns void
language plpgsql security definer set search_path = public
as $$
declare w record; v_day text := to_char(now() at time zone 'Asia/Kolkata', 'YYYY-MM-DD');
begin
  -- Yesterday's reminder is replaced by today's; old news goes after 90 days.
  delete from public.notifications where kind = 'reminder' and key <> 'reminder:' || v_day;
  delete from public.notifications where created_at < now() - interval '90 days';
  for w in
    select x.id, count(*) as n,
           string_agg(public.approval_title(x.flow_id, x.item_id), ', ' order by x.nth) filter (where x.nth <= 3) as items
    from (select u.id, a.flow_id, a.item_id, row_number() over (partition by u.id order by a.created_at, a.id) as nth
          from public.approval_requests a
          cross join lateral unnest(public.approval_stage_people(a.id)) as u(id)
          where a.status = 'pending') x
    group by x.id
  loop
    perform public.notify_people(
      array[w.id], 'reminder',
      case when w.n = 1 then '1 approval is waiting for you' else w.n || ' approvals are waiting for you' end,
      w.items || case when w.n > 3 then ' and ' || (w.n - 3) || ' more' else '' end, '/approvals', 'reminder', 'reminder:' || v_day);
  end loop;
end;
$$;
