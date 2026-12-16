import { NextRequest, NextResponse } from "next/server";
import { createClient } from "@supabase/supabase-js";

export const runtime = "nodejs";

const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
const supabaseAnonKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
const serviceRoleKey = process.env.SUPABASE_SERVICE_ROLE_KEY;

function jsonError(message: string, status: number) {
  return NextResponse.json({ error: message }, { status });
}

async function authorize(request: NextRequest) {
  if (!supabaseUrl || !supabaseAnonKey || !serviceRoleKey) {
    return { error: jsonError("Configuração do Supabase incompleta no servidor.", 500) };
  }

  const authHeader = request.headers.get("authorization") || "";
  const token = authHeader.startsWith("Bearer ")
    ? authHeader.slice(7).trim()
    : "";

  if (!token) {
    return { error: jsonError("Sessão não encontrada.", 401) };
  }

  const authClient = createClient(supabaseUrl, supabaseAnonKey, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
    },
  });

  const {
    data: { user },
    error: userError,
  } = await authClient.auth.getUser(token);

  if (userError || !user) {
    return { error: jsonError("Sessão inválida ou expirada.", 401) };
  }

  const admin: any = createClient(supabaseUrl, serviceRoleKey, {
    auth: {
      persistSession: false,
      autoRefreshToken: false,
    },
  });

  const { data: roleRow, error: roleError } = await admin
    .from("site_admins")
    .select("role, is_active")
    .eq("user_id", user.id)
    .maybeSingle();

  if (
    roleError ||
    !roleRow ||
    !roleRow.is_active ||
    !["owner", "master"].includes(String(roleRow.role))
  ) {
    return {
      error: jsonError(
        "Somente OWNER ou ADM MASTER pode alterar presidentes.",
        403
      ),
    };
  }

  return { admin };
}

async function listAllAuthUsers(admin: any) {
  const users: any[] = [];
  let page = 1;

  while (true) {
    const { data, error } = await admin.auth.admin.listUsers({
      page,
      perPage: 1000,
    });

    if (error) throw error;

    const batch = data?.users || [];
    users.push(...batch);

    if (batch.length < 1000) break;
    page += 1;
  }

  return users;
}

export async function GET(request: NextRequest) {
  const authorized = await authorize(request);

  if ("error" in authorized) {
    return authorized.error;
  }

  const admin = authorized.admin;

  try {
    const [authUsers, teamsResult, adminsResult] = await Promise.all([
      listAllAuthUsers(admin),
      admin
        .from("teams")
        .select("id, name, manager_id, manager_name, presidency_slot")
        .order("name", { ascending: true }),
      admin
        .from("site_admins")
        .select("user_id, role, is_active"),
    ]);

    if (teamsResult.error) throw teamsResult.error;
    if (adminsResult.error) throw adminsResult.error;

    const teams = teamsResult.data || [];

    const protectedIds = new Set(
      (adminsResult.data || [])
        .filter(
          (item: any) =>
            item.is_active && String(item.role) === "owner"
        )
        .map((item: any) => String(item.user_id))
    );

    const teamByManager = new Map<string, any[]>();

    teams.forEach((team: any) => {
      if (team.manager_id) {
        const key = String(team.manager_id);
        teamByManager.set(key, [...(teamByManager.get(key) || []), team]);
      }
    });

    const presidents = authUsers
      .filter((user: any) => !protectedIds.has(String(user.id)))
      .map((user: any) => {
        const assigned = (teamByManager.get(String(user.id)) || []).sort((a,b)=>a.presidency_slot-b.presidency_slot);
        const team = assigned[0] || null;
        const metadata = user.user_metadata || {};

        const name = String(
          metadata.name ||
            metadata.full_name ||
            team?.manager_name ||
            user.email ||
            "Presidente"
        );

        return {
          userId: user.id,
          email: user.email || "",
          name,
          currentTeamId: team?.id ?? null,
          currentTeamName: team?.name ?? null,
          clubs: assigned.map(t => ({ id: t.id, name: t.name, slot: t.presidency_slot })),
        };
      })
      .sort((a: any, b: any) =>
        a.name.localeCompare(b.name, "pt-BR")
      );

    return NextResponse.json({ presidents, teams });
  } catch (error: any) {
    return jsonError(
      error?.message || "Não foi possível carregar os presidentes.",
      500
    );
  }
}

export async function POST(request: NextRequest) {
  const authorized = await authorize(request);

  if ("error" in authorized) {
    return authorized.error;
  }

  const admin = authorized.admin;

  let body: { userId?: string; teamId?: number | string; addSecond?: boolean };

  try {
    body = await request.json();
  } catch {
    return jsonError("Dados inválidos.", 400);
  }

  const userId = String(body.userId || "").trim();
  const teamId = Number(body.teamId);

  if (!userId || !Number.isFinite(teamId)) {
    return jsonError("Presidente ou time inválido.", 400);
  }

  const { data: targetTeam, error: teamError } = await admin
    .from("teams")
    .select("id, name, manager_id")
    .eq("id", teamId)
    .maybeSingle();

  if (teamError || !targetTeam) {
    return jsonError("Time não encontrado.", 404);
  }

  if (
    targetTeam.manager_id &&
    String(targetTeam.manager_id) !== userId
  ) {
    return jsonError("Esse time já possui outro presidente.", 409);
  }

  const {
    data: { user },
    error: userError,
  } = await admin.auth.admin.getUserById(userId);

  if (userError || !user) {
    return jsonError("Usuário não encontrado no Supabase Auth.", 404);
  }

  const metadata = user.user_metadata || {};
  const presidentName = String(
    metadata.name ||
      metadata.full_name ||
      user.email ||
      "Presidente"
  );

  const { data: assignedTeam, error: assignError } = await admin.rpc("admin_assign_president_club", {
    p_user_id: userId,
    p_team_id: teamId,
    p_manager_name: presidentName,
    p_add_second: body.addSecond === true,
  });

  if (assignError || !assignedTeam) {
    return jsonError(assignError?.message || "Não foi possível vincular o clube.", 409);
  }

  return NextResponse.json({
    ok: true,
    president: {
      userId,
      name: presidentName,
      email: user.email || "",
    },
    team: assignedTeam,
  });
}

export async function DELETE(request: NextRequest) {
  const authorized = await authorize(request);

  if ("error" in authorized) {
    return authorized.error;
  }

  const admin = authorized.admin;

  let body: { userId?: string; teamId?: number };

  try {
    body = await request.json();
  } catch {
    return jsonError("Dados inválidos.", 400);
  }

  const userId = String(body.userId || "").trim();

  if (!userId) {
    return jsonError("Presidente inválido.", 400);
  }

  const teamId = Number(body.teamId);
  if (!Number.isSafeInteger(teamId) || teamId <= 0) return jsonError("Selecione o clube para desvincular.",400);
  const { data: removedTeams, error } = await admin.rpc("admin_unassign_president_club", {p_user_id: userId, p_team_id: teamId});

  if (error) {
    return jsonError(
      error.message || "Não foi possível remover o presidente do time.",
      409
    );
  }

  return NextResponse.json({
    ok: true,
    removedTeams: removedTeams || [],
  });
}
