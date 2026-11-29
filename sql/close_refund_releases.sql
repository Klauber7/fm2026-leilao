-- Close refunds to club presidents while retaining historical transactions.
revoke execute on function public.release_player(bigint) from public, anon, authenticated;
revoke execute on function public.release_player_full_refund(bigint) from public, anon, authenticated;
revoke execute on function private.release_player_full_refund(bigint) from public, anon, authenticated;
revoke execute on function public.release_staff(bigint) from public, anon, authenticated;
