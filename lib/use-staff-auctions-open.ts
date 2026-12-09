import { useEffect, useState } from "react";
import { supabase } from "@/lib/supabase";

export function useStaffAuctionsOpen() {
  const [open, setOpen] = useState(false);

  useEffect(() => {
    let mounted = true;
    let timer: number;

    async function refresh() {
      const { data, error } = await supabase.rpc("staff_auctions_are_open");
      if (!mounted) return;

      setOpen(!error && data === true);
      timer = window.setTimeout(refresh, 5000);
    }

    void refresh();

    return () => {
      mounted = false;
      window.clearTimeout(timer);
    };
  }, []);

  return open;
}
