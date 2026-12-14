-- จับคู่การเข้าสู่ระบบ: ให้แอปบนหน้าจอโฮม (iPhone) รับช่วงการล็อกอินต่อจาก Safari
--
-- ปัญหา: บน iPhone แอปที่เพิ่มลงหน้าจอโฮมเก็บข้อมูลแยกจาก Safari และหลังล็อกอิน LINE ระบบเด้งไปจบที่ Safari ไม่กลับเข้าแอปไอคอน
-- วิธีแก้: แอปไอคอนสร้างโทเค็นสุ่ม → ส่งไปล็อกอิน LINE ที่ Safari (แนบโทเค็นไปกับลิงก์) → Safari ล็อกอินเสร็จแล้วบันทึกว่า
--         "โทเค็นนี้ = ผู้ใช้คนนี้" → แอปไอคอนถามหาโทเค็นนั้นแล้วเข้าสู่ระบบให้เอง (ใช้ได้ครั้งเดียว หมดอายุใน 10 นาที)
--
-- ความปลอดภัย:
--   * โทเค็นสุ่ม 48 ตัวอักษร เดาไม่ได้ และถูกลบทันทีหลังใช้ครั้งแรก
--   * เปิด RLS ไม่มี policy → เปิดตารางตรง ๆ ด้วย anon key ไม่ได้ ต้องผ่านฟังก์ชันสองตัวนี้เท่านั้น
--   * การยืนยันตัวตนอยู่ระดับเดียวกับระบบเดิม (ใช้ LINE userId ที่ผูกไว้ใน users.line_user_id)
--
-- รันครั้งเดียวใน Supabase SQL Editor — รันซ้ำได้ปลอดภัย

create table if not exists public.login_pairings (
  token        text primary key,
  user_id      bigint not null,
  line_user_id text not null,
  created_at   timestamptz not null default now()
);

alter table public.login_pairings enable row level security;
revoke all on public.login_pairings from anon, authenticated;

-- Safari เรียก: บันทึกว่าโทเค็นนี้ล็อกอินเป็นผู้ใช้ที่ผูกกับ LINE userId นี้
create or replace function public.pair_complete(p_token text, p_line_user_id text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_user_id bigint;
begin
  if p_token !~ '^[a-f0-9]{32,64}$' or coalesce(p_line_user_id, '') = '' then
    return jsonb_build_object('status', 'INVALID');
  end if;

  delete from public.login_pairings where created_at < now() - interval '15 minutes';

  select u.id into v_user_id from public.users u where u.line_user_id::text = p_line_user_id limit 1;
  if v_user_id is null then
    return jsonb_build_object('status', 'NOT_BOUND');
  end if;

  insert into public.login_pairings (token, user_id, line_user_id)
  values (p_token, v_user_id, p_line_user_id)
  on conflict (token) do update
    set user_id = excluded.user_id, line_user_id = excluded.line_user_id, created_at = now();

  return jsonb_build_object('status', 'OK');
end;
$$;

-- แอปไอคอนเรียก: ถามว่าโทเค็นของฉันถูกจับคู่แล้วหรือยัง (ใช้ได้ครั้งเดียว)
create or replace function public.pair_check(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_row public.login_pairings%rowtype;
  v_user jsonb;
begin
  if p_token !~ '^[a-f0-9]{32,64}$' then
    return jsonb_build_object('status', 'INVALID');
  end if;

  delete from public.login_pairings where created_at < now() - interval '15 minutes';

  delete from public.login_pairings
  where token = p_token and created_at > now() - interval '10 minutes'
  returning * into v_row;

  if not found then
    return jsonb_build_object('status', 'PENDING');
  end if;

  select jsonb_build_object(
           'id', u.id, 'name', u.name, 'status', u.status,
           'line_display_name', u.line_display_name,
           'profile_pic', u.profile_pic,
           'onboarding_completed', coalesce(u.onboarding_completed, false))
    into v_user
  from public.users u where u.id = v_row.user_id;

  return jsonb_build_object('status', 'OK', 'user', v_user, 'line_user_id', v_row.line_user_id);
end;
$$;

grant execute on function public.pair_complete(text, text), public.pair_check(text) to anon, authenticated;

-- ตรวจผล: ควรได้ PENDING (ยังไม่มีใครจับคู่โทเค็นนี้)
select public.pair_check(repeat('a', 48)) as should_be_pending;
