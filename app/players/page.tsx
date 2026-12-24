"use client";
import { ExternalQuotaCounter, useExternalQuota } from "@/app/components/ExternalQuotaCounter";
import PlayerPhoto from "@/app/components/PlayerPhoto";
import { POSITION_SECTIONS } from "@/lib/squad-positions";
import {
  useCallback,
  useEffect,
  useRef,
  useState,
} from "react";
import Link from "next/link";
import { supabase, activeTeamId } from "@/lib/supabase";
import PositionMap from "./PositionMap";
type Player = {
  id: number;
  unique_id: string;
  name: string;
  age: number | null;
  position: string | null;
  position_ratings: number[] | null;
  nationality: string | null;
  club: string | null;
  ca: number | null;
  cp: number | null;
  value: number | null;
  category: string[] | null;
  team_id: number | null;
};
type Team = {
  id: number;
  name: string;
  manager_id: string | null;
};
type TransferWindow = {
  id: number;
  window_number: number;
  name: string;
  status: string;
};
type AttributeFilter = {
  attribute: string;
  min: string;
  max: string;
};
const PAGE_SIZE = 50;
const MAX_ATTRIBUTE_FILTERS = 6;
const PLAYER_MARKET_STATE_KEY = "friendzone-player-market-state";
const PLAYER_MARKET_RETURN_KEY = "friendzone-player-market-return";
type PlayerMarketState = {
  search: string;
  selectedCategory: string;
  minCA: string;
  maxCA: string;
  minCP: string;
  maxCP: string;
  minAge: string;
  maxAge: string;
  minValue: string;
  maxValue: string;
  nationality: string;
  attributeFilters: AttributeFilter[];
  page: number;
  scrollY: number;
  focusedPlayerId?: number;
  focusedOffsetY?: number;
};
function normalizeSearch(value: string) {
  return value
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9\s'-]/g, " ")
    .replace(/\s+/g, " ")
    .trim();
}
const ATTRIBUTE_OPTIONS = [
  "(Tendência) para Saídas da Baliza",
  "Aceleração",
  "Adaptabilidade",
  "Agilidade",
  "Agressividade",
  "Alcance Aéreo",
  "Ambição",
  "Antecipação",
  "Aptidão Física",
  "Bravura",
  "Cabeceamento",
  "Cantos",
  "Comando de Área",
  "Compostura",
  "Comunicação",
  "Concentração",
  "Consistência",
  "Cruzamentos",
  "Decisões",
  "Desarme",
  "Determinação",
  "Equilíbrio",
  "Excentricidade",
  "Finalização",
  "Finta",
  "Força",
  "Imprevisibilidade",
  "Impulsão",
  "Índice de Trabalho",
  "Jogo de Mãos",
  "Jogo Sujo",
  "Jogos Importantes",
  "Lançamentos",
  "Lançamentos Longos",
  "Lealdade",
  "Liderança",
  "Livres",
  "Marcação",
  "Marcação de Penáltis",
  "Passe",
  "Pontapé",
  "Posicionamento",
  "Pressão",
  "Primeiro Toque",
  "Profissionalismo",
  "Propensão a Lesões",
  "Reflexos",
  "Remates de Longe",
  "Resistência",
  "Saídas a Punhos",
  "Sem Bola",
  "Técnica",
  "Temperamento",
  "Trabalho de Equipa",
  "Um Para Um",
  "Velocidade",
  "Versatilidade",
  "Visão de Jogo",
] as const;
const categories = ["Todos", ...POSITION_SECTIONS.map(({ category }) => category)];
function formatMoney(
  value: number | null
) {
  if (
    value === null ||
    value === undefined
  ) {
    return "R$ 0,00";
  }
  return new Intl.NumberFormat(
    "pt-BR",
    {
      style: "currency",
      currency: "BRL",
      minimumFractionDigits: 2,
      maximumFractionDigits: 2,
    }
  ).format(value);
}
function getCategoryLabel(category: string) {
  return POSITION_SECTIONS.find((section) => section.category === category)?.title ?? category;
}
function getCAColor(
  ca: number | null
) {
  if (!ca) {
    return "text-zinc-300";
  }
  if (ca >= 170) {
    return "text-emerald-400";
  }
  if (ca >= 150) {
    return "text-lime-400";
  }
  if (ca >= 130) {
    return "text-yellow-300";
  }
  return "text-zinc-200";
}
export default function PlayersPage() {
  const { quota } = useExternalQuota();
  const [
    players,
    setPlayers,
  ] =
    useState<Player[]>([]);
  const [
    loading,
    setLoading,
  ] =
    useState(true);
  const [
    currentWindow,
    setCurrentWindow,
  ] =
    useState<TransferWindow | null>(
      null
    );
  const [
    search,
    setSearch,
  ] =
    useState("");
  const [
    selectedCategory,
    setSelectedCategory,
  ] =
    useState("Todos");
  const [
    minCA,
    setMinCA,
  ] =
    useState("");
  const [
    maxCA,
    setMaxCA,
  ] =
    useState("");
  const [
    minCP,
    setMinCP,
  ] =
    useState("");
  const [
    maxCP,
    setMaxCP,
  ] =
    useState("");
  const [
    minAge,
    setMinAge,
  ] =
    useState("");
  const [
    maxAge,
    setMaxAge,
  ] =
    useState("");
  const [
    minValue,
    setMinValue,
  ] =
    useState("");
  const [
    maxValue,
    setMaxValue,
  ] =
    useState("");
  const [
    attributeFilters,
    setAttributeFilters,
  ] =
    useState<AttributeFilter[]>([
      {
        attribute: "",
        min: "",
        max: "",
      },
    ]);
  const [
    nationality,
    setNationality,
  ] =
    useState("");
  const [
    page,
    setPage,
  ] =
    useState(1);
  const [
    total,
    setTotal,
  ] =
    useState(0);
  const [
    myTeam,
    setMyTeam,
  ] =
    useState<Team | null>(null);
  const [
    shoppingListIds,
    setShoppingListIds,
  ] =
    useState<Set<number>>(
      new Set()
    );
  const [
    shoppingLoadingId,
    setShoppingLoadingId,
  ] =
    useState<number | null>(
      null
    );
  const [
    shoppingMessage,
    setShoppingMessage,
  ] =
    useState("");
  const [
    marketStateReady,
    setMarketStateReady,
  ] =
    useState(false);
  const restoreScrollYRef =
    useRef(0);
  const restoreFocusRef = useRef<{ id: number; offsetY: number } | null>(null);
  const leavingForProfileRef = useRef(false);
  const shouldRestoreScrollRef = useRef(false);
  const restoreScrollDoneRef =
    useRef(false);
  const skipNextStateSaveRef =
    useRef(true);
  const saveMarketState =
    useCallback((focusedPlayerId?: number) => {
      if (
        typeof window ===
          "undefined" ||
        !marketStateReady ||
        !restoreScrollDoneRef.current ||
        (leavingForProfileRef.current && focusedPlayerId === undefined)
      ) {
        return;
      }
      if (focusedPlayerId !== undefined) {
        leavingForProfileRef.current = true;
      }
      const focusedCard = focusedPlayerId !== undefined
        ? document.getElementById(`market-player-${focusedPlayerId}`)
        : null;
      const state:
        PlayerMarketState = {
        search,
        selectedCategory,
        minCA,
        maxCA,
        minCP,
        maxCP,
        minAge,
        maxAge,
        minValue,
        maxValue,
        nationality,
        attributeFilters,
        page,
        scrollY:
          window.scrollY,
        ...(focusedCard && focusedPlayerId !== undefined
          ? {
              focusedPlayerId,
              focusedOffsetY: focusedCard.getBoundingClientRect().top,
            }
          : {}),
      };
      const serialized =
        JSON.stringify(state);
      sessionStorage.setItem(
        PLAYER_MARKET_STATE_KEY,
        serialized
      );
      localStorage.setItem(
        PLAYER_MARKET_STATE_KEY,
        serialized
      );
    }, [
      marketStateReady,
      search,
      selectedCategory,
      minCA,
      maxCA,
      minCP,
      maxCP,
      minAge,
      maxAge,
      minValue,
      maxValue,
      nationality,
      attributeFilters,
      page,
    ]);
  /*
    RESTAURA PESQUISA, FILTROS,
    PÁGINA E POSIÇÃO DA TELA
  */
  useEffect(() => {
    if (
      typeof window ===
      "undefined"
    ) {
      return;
    }
    try {
      shouldRestoreScrollRef.current = sessionStorage.getItem(PLAYER_MARKET_RETURN_KEY) === "1";
      const raw =
        sessionStorage.getItem(
          PLAYER_MARKET_STATE_KEY
        ) ||
        localStorage.getItem(
          PLAYER_MARKET_STATE_KEY
        );
      if (raw) {
        const saved =
          JSON.parse(
            raw
          ) as Partial<PlayerMarketState>;
        if (
          typeof saved.search ===
          "string"
        ) {
          setSearch(
            saved.search
          );
        }
        if (
          typeof saved.selectedCategory ===
          "string"
        ) {
          setSelectedCategory(
            categories.includes(saved.selectedCategory) ? saved.selectedCategory : "Todos"
          );
        }
        if (
          typeof saved.minCA ===
          "string"
        ) {
          setMinCA(saved.minCA);
        }
        if (
          typeof saved.maxCA ===
          "string"
        ) {
          setMaxCA(saved.maxCA);
        }
        if (
          typeof saved.minCP ===
          "string"
        ) {
          setMinCP(saved.minCP);
        }
        if (
          typeof saved.maxCP ===
          "string"
        ) {
          setMaxCP(saved.maxCP);
        }
        if (
          typeof saved.minAge ===
          "string"
        ) {
          setMinAge(
            saved.minAge
          );
        }
        if (
          typeof saved.maxAge ===
          "string"
        ) {
          setMaxAge(
            saved.maxAge
          );
        }
        if (
          typeof saved.minValue ===
          "string"
        ) {
          setMinValue(
            saved.minValue
          );
        }
        if (
          typeof saved.maxValue ===
          "string"
        ) {
          setMaxValue(
            saved.maxValue
          );
        }
        if (
          typeof saved.nationality ===
          "string"
        ) {
          setNationality(
            saved.nationality
          );
        }
        if (
          Array.isArray(
            saved.attributeFilters
          )
        ) {
          setAttributeFilters(
            saved.attributeFilters
          );
        }
        if (
          typeof saved.page ===
            "number" &&
          Number.isFinite(
            saved.page
          ) &&
          saved.page > 0
        ) {
          setPage(
            saved.page
          );
        }
        if (
          typeof saved.scrollY ===
            "number" &&
          Number.isFinite(
            saved.scrollY
          )
        ) {
          restoreScrollYRef.current =
            saved.scrollY;
        }
        if (
          typeof saved.focusedPlayerId === "number" &&
          typeof saved.focusedOffsetY === "number" &&
          Number.isFinite(saved.focusedOffsetY)
        ) {
          restoreFocusRef.current = {
            id: saved.focusedPlayerId,
            offsetY: saved.focusedOffsetY,
          };
        }
      }
    } catch (error) {
      console.error(
        "Erro ao restaurar estado do mercado de jogadores:",
        error
      );
    } finally {
      skipNextStateSaveRef.current =
        true;
      setMarketStateReady(
        true
      );
    }
  }, []);
  /*
    SALVA O ESTADO DO MERCADO
  */
  useEffect(() => {
    if (
      !marketStateReady ||
      typeof window ===
        "undefined"
    ) {
      return;
    }
    if (
      skipNextStateSaveRef.current
    ) {
      skipNextStateSaveRef.current =
        false;
    } else {
      saveMarketState();
    }
    const handleScroll =
      () => {
        saveMarketState();
      };
    const handlePageHide =
      () => {
        saveMarketState();
      };
    window.addEventListener(
      "scroll",
      handleScroll,
      { passive: true }
    );
    window.addEventListener(
      "pagehide",
      handlePageHide
    );
    return () => {
      window.removeEventListener(
        "scroll",
        handleScroll
      );
      window.removeEventListener(
        "pagehide",
        handlePageHide
      );
    };
  }, [
    marketStateReady,
    saveMarketState,
  ]);
  /*
    RESTAURA POSIÇÃO DA PESQUISA.
    Espera os cards renderizarem e a página atingir
    a altura necessária, sem sobrescrever scrollY com zero.
  */
  useEffect(() => {
    if (
      !marketStateReady ||
      loading ||
      restoreScrollDoneRef.current ||
      typeof window === "undefined"
    ) {
      return;
    }

    if (!shouldRestoreScrollRef.current) {
      restoreScrollDoneRef.current = true;
      return;
    }
    const targetY = Math.max(0, restoreScrollYRef.current);
    let frame = 0;
    let attempts = 0;

    const restorePosition = () => {
      const maxY = Math.max(
        0,
        document.documentElement.scrollHeight - window.innerHeight
      );
      const focus = restoreFocusRef.current;
      const card = focus
        ? document.getElementById(`market-player-${focus.id}`)
        : null;

      // Aguarda a lista e a página restauradas antes de reposicionar.
      if (!card && maxY < targetY && attempts < 120) {
        attempts += 1;
        frame = window.requestAnimationFrame(restorePosition);
        return;
      }

      const cardY = card && focus
        ? window.scrollY + card.getBoundingClientRect().top - focus.offsetY
        : targetY;
      window.scrollTo({
        top: Math.min(Math.max(0, cardY), maxY),
        behavior: "instant",
      });
      restoreScrollDoneRef.current = true;
      shouldRestoreScrollRef.current = false;
      sessionStorage.removeItem(PLAYER_MARKET_RETURN_KEY);
    };

    // Aguarda a renderização da grade antes de tentar a restauração.
    frame = window.requestAnimationFrame(() => {
      frame = window.requestAnimationFrame(restorePosition);
    });
    return () => window.cancelAnimationFrame(frame);
  }, [marketStateReady, loading, players.length]);

  /*
    CARREGA CLUBE DO PRESIDENTE
    E LISTA DE COMPRAS
  */
  const loadShoppingList =
    useCallback(async () => {
      const {
        data: { user },
        error: authError,
      } =
        await supabase.auth.getUser();
      if (
        authError ||
        !user
      ) {
        setMyTeam(null);
        setShoppingListIds(
          new Set()
        );
        return;
      }
      const {
        data: teamData,
        error: teamError,
      } =
        await supabase
          .from("teams")
          .select(`
            id,
            name,
            manager_id
          `)
          .eq("manager_id", user.id).eq("id", await activeTeamId())
          .maybeSingle();
      if (
        teamError ||
        !teamData
      ) {
        if (teamError) {
          console.error(
            "Erro ao identificar clube:",
            teamError
          );
        }
        setMyTeam(null);
        setShoppingListIds(
          new Set()
        );
        return;
      }
      setMyTeam(
        teamData as Team
      );
      const {
        data: listData,
        error: listError,
      } =
        await supabase
          .from(
            "player_shopping_list"
          )
          .select(
            "player_id"
          )
          .eq(
            "team_id",
            teamData.id
          );
      if (listError) {
        console.error(
          "Erro ao carregar lista de compras:",
          listError
        );
        setShoppingListIds(
          new Set()
        );
        return;
      }
      setShoppingListIds(
        new Set(
          (listData || []).map(
            (row: any) =>
              Number(
                row.player_id
              )
          )
        )
      );
    }, []);
  async function toggleShoppingList(
    player: Player
  ) {
    let team = myTeam;
    setShoppingLoadingId(
      player.id
    );
    setShoppingMessage("");
    if (!team) {
      const {
        data: { user },
        error: authError,
      } =
        await supabase.auth.getUser();
      if (
        authError ||
        !user
      ) {
        setShoppingMessage(
          "Você precisa estar logado para adicionar jogadores à lista."
        );
        setShoppingLoadingId(
          null
        );
        return;
      }
      const {
        data: teamData,
        error: teamError,
      } =
        await supabase
          .from("teams")
          .select(`
            id,
            name,
            manager_id
          `)
          .eq("manager_id", user.id).eq("id", await activeTeamId())
          .limit(1)
          .maybeSingle();
      if (
        teamError ||
        !teamData
      ) {
        console.error(
          "Erro ao identificar clube:",
          teamError
        );
        setShoppingMessage(
          "Não foi possível identificar o seu clube."
        );
        setShoppingLoadingId(
          null
        );
        return;
      }
      team = teamData as Team;
      setMyTeam(team);
    }
    const isSaved =
      shoppingListIds.has(
        player.id
      );
    if (isSaved) {
      const { error } =
        await supabase
          .from(
            "player_shopping_list"
          )
          .delete()
          .eq(
            "team_id",
            team.id
          )
          .eq(
            "player_id",
            player.id
          );
      if (error) {
        console.error(
          "Erro ao remover da lista:",
          error
        );
        setShoppingMessage(
          `Erro ao remover: ${error.message}`
        );
        setShoppingLoadingId(
          null
        );
        return;
      }
      setShoppingListIds(
        (current) => {
          const next =
            new Set(current);
          next.delete(
            player.id
          );
          return next;
        }
      );
      setShoppingMessage(
        `${player.name} foi removido da sua lista de compras.`
      );
    } else {
      const { error } =
        await supabase
          .from(
            "player_shopping_list"
          )
          .insert({
            team_id:
              team.id,
            player_id:
              player.id,
          });
      if (error) {
        console.error(
          "Erro ao adicionar à lista:",
          error
        );
        if (
          error.code === "23505" ||
          String(
            error.message || ""
          )
            .toLowerCase()
            .includes(
              "duplicate"
            )
        ) {
          await loadShoppingList();
          setShoppingMessage(
            `${player.name} já está na sua lista de compras.`
          );
        } else {
          setShoppingMessage(
            `Erro ao adicionar: ${error.message}`
          );
        }
        setShoppingLoadingId(
          null
        );
        return;
      }
      setShoppingListIds(
        (current) => {
          const next =
            new Set(current);
          next.add(
            player.id
          );
          return next;
        }
      );
      setShoppingMessage(
        `${player.name} foi adicionado à sua lista de compras.`
      );
    }
    setShoppingLoadingId(
      null
    );
  }
  /*
    CARREGA STATUS
    DA JANELA
  */
  const loadTransferWindow =
    useCallback(async () => {
      const {
        data,
        error,
      } =
        await supabase
          .from(
            "transfer_windows"
          )
          .select(`
            id,
            window_number,
            name,
            status
          `)
          .eq(
            "status",
            "open"
          )
          .order(
            "window_number",
            {
              ascending: false,
            }
          )
          .limit(1)
          .maybeSingle();
      if (error) {
        console.error(
          "Erro ao carregar janela:",
          error
        );
        setCurrentWindow(
          null
        );
        return;
      }
      setCurrentWindow(
        data
          ? (data as TransferWindow)
          : null
      );
    }, []);
  /*
    CARREGA JOGADORES
  */
  const loadPlayers =
    useCallback(
      async (
        resetPage = false
      ) => {
        setLoading(true);
        const currentPage =
          resetPage
            ? 1
            : page;
        if (
          resetPage &&
          page !== 1
        ) {
          setPage(1);
          setLoading(false);
          return;
        }
        const from =
          (currentPage - 1) *
          PAGE_SIZE;
        /*
          FILTRO UNIFICADO NO POSTGRESQL
          Todos os filtros agora são processados juntos:
          - categoria
          - nome
          - nacionalidade
          - CA
          - CP
          - idade
          - preço
          - até 6 atributos
          Isso evita a antiga lista gigante de IDs usada pelo
          filter_player_ids_by_attributes e corrige o problema
          de preço + atributo retornar zero resultados.
        */
        const activeAttributeFilters =
          attributeFilters.filter(
            (filter) =>
              filter.attribute &&
              (
                filter.min ||
                filter.max
              )
          );
        const normalizedSearch =
          normalizeSearch(
            search
          );
        try {
          const {
            data,
            error:
              searchError,
          } =
            await supabase.rpc(
              "search_players_market_filtered",
              {
                p_filters:
                  activeAttributeFilters.map(
                    (filter) => ({
                      attribute:
                        filter.attribute,
                      min:
                        filter.min
                          ? Number(
                              filter.min
                            )
                          : null,
                      max:
                        filter.max
                          ? Number(
                              filter.max
                            )
                          : null,
                    })
                  ),
                p_category:
                  selectedCategory !==
                  "Todos"
                    ? selectedCategory
                    : null,
                p_search:
                  normalizedSearch ||
                  null,
                p_nationality:
                  nationality.trim() ||
                  null,
                p_min_ca:
                  minCA
                    ? Number(
                        minCA
                      )
                    : null,
                p_max_ca:
                  maxCA
                    ? Number(
                        maxCA
                      )
                    : null,
                p_min_cp:
                  minCP
                    ? Number(
                        minCP
                      )
                    : null,
                p_max_cp:
                  maxCP
                    ? Number(
                        maxCP
                      )
                    : null,
                p_min_age:
                  minAge
                    ? Number(
                        minAge
                      )
                    : null,
                p_max_age:
                  maxAge
                    ? Number(
                        maxAge
                      )
                    : null,
                p_min_value:
                  minValue
                    ? Number(
                        minValue
                      )
                    : null,
                p_max_value:
                  maxValue
                    ? Number(
                        maxValue
                      )
                    : null,
                p_offset:
                  from,
                p_limit:
                  PAGE_SIZE,
              }
            );
          if (
            searchError
          ) {
            console.error(
              "Erro ao carregar jogadores:",
              searchError
            );
            setPlayers([]);
            setTotal(0);
            setLoading(false);
            return;
          }
          const result =
            (
              data ||
              {}
            ) as {
              items?: Player[];
              total?: number;
            };
          setPlayers(
            Array.isArray(
              result.items
            )
              ? result.items
              : []
          );
          setTotal(
            Number(
              result.total ||
                0
            )
          );
        } catch (
          error
        ) {
          console.error(
            "Erro ao carregar jogadores:",
            error
          );
          setPlayers([]);
          setTotal(0);
        }
        setLoading(false);
      },
      [
        page,
        selectedCategory,
        search,
        nationality,
        minCA,
        maxCA,
        minCP,
        maxCP,
        minAge,
        maxAge,
        minValue,
        maxValue,
        attributeFilters,
      ]
    );
  /*
    LOAD INICIAL
  */
  useEffect(() => {
    if (
      !marketStateReady
    ) {
      return;
    }
    loadTransferWindow();
    loadPlayers();
    loadShoppingList();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [
    marketStateReady,
    page,
    selectedCategory,
  ]);
  /*
    REALTIME DA JANELA
  */
  useEffect(() => {
    const channel =
      supabase
        .channel(
          "players-transfer-window"
        )
        .on(
          "postgres_changes",
          {
            event: "*",
            schema:
              "public",
            table:
              "transfer_windows",
          },
          () => {
            loadTransferWindow();
          }
        )
        .subscribe();
    return () => {
      supabase.removeChannel(
        channel
      );
    };
  }, [
    loadTransferWindow,
  ]);
  /*
    CATEGORIA
  */
  function handleCategory(
    category: string
  ) {
    setSelectedCategory(
      category
    );
    if (
      page !== 1
    ) {
      setPage(1);
    }
  }
  /*
    BUSCAR
  */
  async function handleSearch() {
    if (
      page !== 1
    ) {
      setPage(1);
      return;
    }
    await loadPlayers();
  }
  /*
    FILTROS DE ATRIBUTOS
  */
  function updateAttributeFilter(
    index: number,
    field: keyof AttributeFilter,
    value: string
  ) {
    setAttributeFilters(
      (current) =>
        current.map(
          (filter, filterIndex) =>
            filterIndex === index
              ? {
                  ...filter,
                  [field]: value,
                  ...(field === "attribute" &&
                  !value
                    ? {
                        min: "",
                        max: "",
                      }
                    : {}),
                }
              : filter
        )
    );
  }
  function addAttributeFilter() {
    setAttributeFilters(
      (current) => {
        if (
          current.length >=
          MAX_ATTRIBUTE_FILTERS
        ) {
          return current;
        }
        return [
          ...current,
          {
            attribute: "",
            min: "",
            max: "",
          },
        ];
      }
    );
  }
  function removeAttributeFilter(
    index: number
  ) {
    setAttributeFilters(
      (current) => {
        if (current.length === 1) {
          return [
            {
              attribute: "",
              min: "",
              max: "",
            },
          ];
        }
        return current.filter(
          (_, filterIndex) =>
            filterIndex !== index
        );
      }
    );
  }
  /*
    LIMPAR
  */
  function clearFilters() {
    if (
      typeof window !==
      "undefined"
    ) {
      sessionStorage.removeItem(
        PLAYER_MARKET_STATE_KEY
      );
      localStorage.removeItem(PLAYER_MARKET_STATE_KEY);
      sessionStorage.removeItem(PLAYER_MARKET_RETURN_KEY);
      localStorage.removeItem(PLAYER_MARKET_STATE_KEY);
      restoreScrollYRef.current =
        0;
      restoreFocusRef.current = null;
      leavingForProfileRef.current = false;
      restoreScrollDoneRef.current =
        true;
    }
    setSearch("");
    setMinCA("");
    setMaxCA("");
    setMinCP("");
    setMaxCP("");
    setMinAge("");
    setMaxAge("");
    setMinValue("");
    setMaxValue("");
    setAttributeFilters([
      {
        attribute: "",
        min: "",
        max: "",
      },
    ]);
    setNationality("");
    setSelectedCategory(
      "Todos"
    );
    setPage(1);
    setTimeout(
      () => {
        loadPlayers(
          true
        );
      },
      100
    );
  }
  const totalPages =
    Math.max(
      1,
      Math.ceil(
        total /
          PAGE_SIZE
      )
    );
  const marketOpen =
    Boolean(
      currentWindow
    );
  return (
    <main className="min-h-screen bg-zinc-950 text-white">
      <div className="mx-auto max-w-[1550px] px-4 py-5">
        {/* CABEÇALHO */}
        <div className="mb-5">
          <div className="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
            <div>
              <h1 className="text-4xl font-black text-white">
                Jogadores
              </h1>
              <p className="mt-1 text-sm text-zinc-400">
                {total.toLocaleString(
                  "pt-BR"
                )}{" "}
                jogadores encontrados
              </p>
            </div>
            <div className="flex flex-col gap-2">
            <Link
              href="/transfers/shopping-list"
              className="inline-flex items-center justify-center rounded-xl border border-indigo-500/30 bg-indigo-500/10 px-5 py-3 text-sm font-black text-indigo-300 transition hover:bg-indigo-500/20"
            >
              🛒 Minha Lista ({shoppingListIds.size})
            </Link>
            <Link href="/planning" className="inline-flex items-center justify-center rounded-xl border border-green-500/30 bg-green-500/10 px-5 py-3 text-sm font-black text-green-300 transition hover:bg-green-500/20">
              ⚽ Meu planejamento
            </Link>
            </div>
          </div>
        </div>
        <ExternalQuotaCounter quota={quota} />
        {/* STATUS DO MERCADO */}
        {marketOpen ? (
          <div className="mb-4 rounded-xl border border-green-500/40 bg-green-500/10 p-4">
            <div className="flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
              <div>
                <p className="font-black text-green-400">
                  🟢 LEILÕES DE JOGADORES ABERTOS
                </p>
                <p className="mt-1 text-xs text-zinc-300">
                  Jogadores disponíveis no Mercado podem receber o primeiro lance.
                </p>
              </div>
              <span className="rounded-lg border border-green-500/30 px-3 py-1 text-xs font-black text-green-400">
                JANELA{" "}
                {
                  currentWindow
                    ?.window_number
                }
              </span>
            </div>
          </div>
        ) : (
          <div className="mb-4 rounded-xl border border-red-500/40 bg-red-500/10 p-4">
            <div className="flex items-start gap-3">
              <span className="text-2xl">
                🔒
              </span>
              <div>
                <p className="font-black text-red-400">
                  MERCADO FECHADO
                </p>
                <p className="mt-1 text-xs text-zinc-300">
                  A janela de transferências está fechada. Nenhum jogador pode receber lance neste momento.
                </p>
              </div>
            </div>
          </div>
        )}
        {shoppingMessage && (
          <div className="mb-4 rounded-xl border border-indigo-500/30 bg-indigo-500/10 p-4 text-sm font-bold text-indigo-200">
            {shoppingMessage}
          </div>
        )}
        {/* CATEGORIAS */}
        <div className="mb-4 overflow-x-auto">
          <div className="flex min-w-max gap-2">
            {categories.map(
              (
                category
              ) => {
                const active =
                  selectedCategory ===
                  category;
                return (
                  <button
                    key={
                      category
                    }
                    type="button"
                    onClick={() =>
                      handleCategory(
                        category
                      )
                    }
                    className={`rounded-lg px-4 py-2 text-sm font-bold transition ${
                      active
                        ? "bg-indigo-700 text-white"
                        : "border border-zinc-800 bg-zinc-900 text-zinc-300 hover:bg-zinc-800"
                    }`}
                  >
                    {getCategoryLabel(
                      category
                    )}
                  </button>
                );
              }
            )}
          </div>
        </div>
        {/* FILTROS */}
        <div className="mb-5 rounded-2xl border border-zinc-800 bg-zinc-900 p-4 shadow-lg">
          <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
            <input
              type="text"
              placeholder="Buscar jogador..."
              value={
                search
              }
              onChange={(
                event
              ) =>
                setSearch(
                  event.target.value
                )
              }
              onKeyDown={(
                event
              ) => {
                if (
                  event.key ===
                  "Enter"
                ) {
                  handleSearch();
                }
              }}
              className="rounded-lg border border-zinc-700 bg-zinc-950 px-3 py-2 text-sm text-white outline-none placeholder:text-zinc-500 focus:border-indigo-500"
            />
            <input
              type="text"
              placeholder="Nacionalidade"
              value={
                nationality
              }
              onChange={(
                event
              ) =>
                setNationality(
                  event.target.value
                )
              }
              onKeyDown={(
                event
              ) => {
                if (
                  event.key ===
                  "Enter"
                ) {
                  handleSearch();
                }
              }}
              className="rounded-lg border border-zinc-700 bg-zinc-950 px-3 py-2 text-sm text-white outline-none placeholder:text-zinc-500 focus:border-indigo-500"
            />
            <input
              type="number"
              placeholder="Preço mínimo"
              value={
                minValue
              }
              onChange={(
                event
              ) =>
                setMinValue(
                  event.target.value
                )
              }
              onKeyDown={(
                event
              ) => {
                if (
                  event.key ===
                  "Enter"
                ) {
                  handleSearch();
                }
              }}
              className="rounded-lg border border-zinc-700 bg-zinc-950 px-3 py-2 text-sm text-white outline-none placeholder:text-zinc-500 focus:border-indigo-500"
            />
            <input
              type="number"
              placeholder="Preço máximo"
              value={
                maxValue
              }
              onChange={(
                event
              ) =>
                setMaxValue(
                  event.target.value
                )
              }
              onKeyDown={(
                event
              ) => {
                if (
                  event.key ===
                  "Enter"
                ) {
                  handleSearch();
                }
              }}
              className="rounded-lg border border-zinc-700 bg-zinc-950 px-3 py-2 text-sm text-white outline-none placeholder:text-zinc-500 focus:border-indigo-500"
            />
            <input
              type="number"
              placeholder="CA mínimo"
              value={
                minCA
              }
              onChange={(
                event
              ) =>
                setMinCA(
                  event.target.value
                )
              }
              className="rounded-lg border border-zinc-700 bg-zinc-950 px-3 py-2 text-sm text-white outline-none placeholder:text-zinc-500 focus:border-indigo-500"
            />
            <input
              type="number"
              placeholder="CA máximo"
              value={
                maxCA
              }
              onChange={(
                event
              ) =>
                setMaxCA(
                  event.target.value
                )
              }
              className="rounded-lg border border-zinc-700 bg-zinc-950 px-3 py-2 text-sm text-white outline-none placeholder:text-zinc-500 focus:border-indigo-500"
            />
            <input
              type="number"
              placeholder="CP mínimo"
              value={
                minCP
              }
              onChange={(
                event
              ) =>
                setMinCP(
                  event.target.value
                )
              }
              className="rounded-lg border border-zinc-700 bg-zinc-950 px-3 py-2 text-sm text-white outline-none placeholder:text-zinc-500 focus:border-indigo-500"
            />
            <input
              type="number"
              placeholder="CP máximo"
              value={
                maxCP
              }
              onChange={(
                event
              ) =>
                setMaxCP(
                  event.target.value
                )
              }
              className="rounded-lg border border-zinc-700 bg-zinc-950 px-3 py-2 text-sm text-white outline-none placeholder:text-zinc-500 focus:border-indigo-500"
            />
            <input
              type="number"
              placeholder="Idade mínima"
              value={
                minAge
              }
              onChange={(
                event
              ) =>
                setMinAge(
                  event.target.value
                )
              }
              className="rounded-lg border border-zinc-700 bg-zinc-950 px-3 py-2 text-sm text-white outline-none placeholder:text-zinc-500 focus:border-indigo-500"
            />
            <input
              type="number"
              placeholder="Idade máxima"
              value={
                maxAge
              }
              onChange={(
                event
              ) =>
                setMaxAge(
                  event.target.value
                )
              }
              className="rounded-lg border border-zinc-700 bg-zinc-950 px-3 py-2 text-sm text-white outline-none placeholder:text-zinc-500 focus:border-indigo-500"
            />
          </div>
          <div className="mt-3 rounded-xl border border-zinc-800 bg-zinc-950/60 p-3">
            <div className="mb-3 flex flex-col gap-2 sm:flex-row sm:items-center sm:justify-between">
              <div>
                <div className="text-xs font-black uppercase tracking-wider text-indigo-300">
                  Filtros por atributos
                </div>
                <div className="mt-1 text-xs text-zinc-500">
                  Combine até 6 atributos. Todos os filtros serão aplicados juntos.
                </div>
              </div>
              <div className="text-xs font-bold text-zinc-400">
                {attributeFilters.length}/{MAX_ATTRIBUTE_FILTERS}
              </div>
            </div>
            <div className="space-y-3">
              {attributeFilters.map(
                (filter, index) => (
                  <div
                    key={index}
                    className="grid gap-3 rounded-lg border border-zinc-800 bg-zinc-900/60 p-3 sm:grid-cols-[minmax(0,1fr)_160px_160px_auto]"
                  >
                    <select
                      value={
                        filter.attribute
                      }
                      onChange={(event) =>
                        updateAttributeFilter(
                          index,
                          "attribute",
                          event.target.value
                        )
                      }
                      className="rounded-lg border border-zinc-700 bg-zinc-950 px-3 py-2 text-sm text-white outline-none focus:border-indigo-500"
                    >
                      <option value="">
                        Atributo {index + 1}
                      </option>
                      {ATTRIBUTE_OPTIONS.map(
                        (attribute) => (
                          <option
                            key={
                              attribute
                            }
                            value={
                              attribute
                            }
                            disabled={attributeFilters.some(
                              (
                                currentFilter,
                                currentIndex
                              ) =>
                                currentIndex !==
                                  index &&
                                currentFilter.attribute ===
                                  attribute
                            )}
                          >
                            {attribute}
                          </option>
                        )
                      )}
                    </select>
                    <input
                      type="number"
                      min="1"
                      max="20"
                      placeholder="Mínimo (1-20)"
                      value={filter.min}
                      disabled={
                        !filter.attribute
                      }
                      onChange={(event) =>
                        updateAttributeFilter(
                          index,
                          "min",
                          event.target.value
                        )
                      }
                      onKeyDown={(event) => {
                        if (
                          event.key ===
                          "Enter"
                        ) {
                          handleSearch();
                        }
                      }}
                      className="rounded-lg border border-zinc-700 bg-zinc-950 px-3 py-2 text-sm text-white outline-none placeholder:text-zinc-500 focus:border-indigo-500 disabled:cursor-not-allowed disabled:opacity-40"
                    />
                    <input
                      type="number"
                      min="1"
                      max="20"
                      placeholder="Máximo (1-20)"
                      value={filter.max}
                      disabled={
                        !filter.attribute
                      }
                      onChange={(event) =>
                        updateAttributeFilter(
                          index,
                          "max",
                          event.target.value
                        )
                      }
                      onKeyDown={(event) => {
                        if (
                          event.key ===
                          "Enter"
                        ) {
                          handleSearch();
                        }
                      }}
                      className="rounded-lg border border-zinc-700 bg-zinc-950 px-3 py-2 text-sm text-white outline-none placeholder:text-zinc-500 focus:border-indigo-500 disabled:cursor-not-allowed disabled:opacity-40"
                    />
                    <button
                      type="button"
                      onClick={() =>
                        removeAttributeFilter(
                          index
                        )
                      }
                      className="rounded-lg border border-red-500/30 bg-red-500/10 px-3 py-2 text-sm font-black text-red-300 transition hover:bg-red-500/20"
                      title="Remover atributo"
                    >
                      ✕
                    </button>
                  </div>
                )
              )}
            </div>
            <div className="mt-3">
              <button
                type="button"
                onClick={
                  addAttributeFilter
                }
                disabled={
                  attributeFilters.length >=
                  MAX_ATTRIBUTE_FILTERS
                }
                className="rounded-lg border border-indigo-500/30 bg-indigo-500/10 px-4 py-2 text-sm font-black text-indigo-300 transition hover:bg-indigo-500/20 disabled:cursor-not-allowed disabled:opacity-40"
              >
                + Adicionar atributo
              </button>
            </div>
          </div>
          <div className="mt-3 flex gap-2">
            <button
              type="button"
              onClick={
                handleSearch
              }
              className="rounded-lg bg-indigo-700 px-5 py-2 text-sm font-bold text-white hover:bg-indigo-600"
            >
              Buscar
            </button>
            <button
              type="button"
              onClick={
                clearFilters
              }
              className="rounded-lg bg-zinc-800 px-5 py-2 text-sm font-bold text-zinc-200 hover:bg-zinc-700"
            >
              Limpar
            </button>
          </div>
        </div>
        {/* CARDS */}
        {loading ? (
          <div className="rounded-2xl border border-zinc-800 bg-zinc-900 p-12 text-center text-zinc-400 shadow-lg">
            Carregando jogadores...
          </div>
        ) : players.length ===
          0 ? (
          <div className="rounded-2xl border border-zinc-800 bg-zinc-900 p-12 text-center text-zinc-400 shadow-lg">
            Nenhum jogador encontrado.
          </div>
        ) : (
          <div className="grid grid-cols-1 gap-3 sm:grid-cols-2 md:grid-cols-3 lg:grid-cols-4 xl:grid-cols-5">
            {players.map(
              (
                player
              ) => (
                <div
                  key={
                    player.id
                  }
                  id={`market-player-${player.id}`}
                  className="group overflow-hidden rounded-xl border border-zinc-800 bg-zinc-900 p-4 shadow-md"
                >
                  {/* ID */}
                  <div className="mb-3 text-[12px] font-bold text-zinc-400">
                    ID do jogador -{" "}
                    <span className="font-black text-zinc-200">
                      {
                        player.unique_id
                      }
                    </span>
                  </div>
                  <Link
                    href={`/players/${player.id}`}
                    onClick={() => {
                      saveMarketState(player.id);
                      sessionStorage.setItem(PLAYER_MARKET_RETURN_KEY, "1");
                    }}
                    className="block"
                  >
                    <PlayerPhoto name={player.name} uniqueId={player.unique_id} className="h-20 w-20" />
                    {/* NOME */}
                    <div className="mt-4 text-[14px] font-black text-white group-hover:text-indigo-300">
                      {
                        player.name
                      }{" "}
                      -{" "}
                      {
                        player.age ??
                        "-"
                      }{" "}
                      anos
                    </div>
                    <div className="mt-3 flex items-start justify-between gap-2">
                      <div className="min-w-0">
                        <div className="break-words text-sm font-medium text-zinc-300">
                          {player.nationality || "-"}
                        </div>
                        <div className="mt-3 text-sm font-black text-zinc-200">
                          CA -{" "}
                          <span className={getCAColor(player.ca)}>{player.ca ?? "-"}</span>
                        </div>
                        <div className="mt-2 text-sm font-black text-zinc-200">
                          CP -{" "}
                          <span className="text-sky-400">{player.cp ?? "-"}</span>
                        </div>
                      </div>
                      <PositionMap ratings={player.position_ratings} compact />
                    </div>
                    {/* CLUBE */}
                    <div className="mt-3 truncate text-[14px] font-semibold text-zinc-200">
                      {
                        player.club ||
                        "-"
                      }
                    </div>
                    {/* POSIÇÃO */}
                    <div className="mt-2 truncate text-[13px] font-medium text-zinc-400">
                      {
                        player.position ||
                        "-"
                      }
                    </div>
                  </Link>
                  {/* BOTÃO DE LANCE */}
                  {marketOpen ? (
                    <Link
                      href={`/players/${player.id}`}
                      onClick={() => {
                        saveMarketState(player.id);
                        sessionStorage.setItem(PLAYER_MARKET_RETURN_KEY, "1");
                      }}
                      className="mt-4 block w-full rounded-lg bg-green-600 px-3 py-2 text-center text-[12px] font-black text-white transition hover:bg-green-500"
                    >
                      DAR LANCE —{" "}
                      {formatMoney(
                        player.value
                      )}
                    </Link>
                  ) : (
                    <button
                      type="button"
                      disabled
                      className="mt-4 w-full cursor-not-allowed rounded-lg border border-red-500/30 bg-red-500/10 px-3 py-2 text-[12px] font-black text-red-400"
                    >
                      🔒 MERCADO FECHADO
                    </button>
                  )}
                  {/* LISTA DE COMPRAS */}
                  <button
                    type="button"
                    disabled={
                      shoppingLoadingId ===
                        player.id
                    }
                    onClick={() =>
                      toggleShoppingList(
                        player
                      )
                    }
                    className={`mt-2 w-full rounded-lg px-3 py-2 text-[12px] font-black transition disabled:cursor-not-allowed disabled:opacity-50 ${
                      shoppingListIds.has(
                        player.id
                      )
                        ? "border border-indigo-500/40 bg-indigo-500/10 text-indigo-300 hover:bg-indigo-500/20"
                        : "border border-zinc-700 bg-zinc-950 text-zinc-200 hover:border-indigo-500/40 hover:text-indigo-300"
                    }`}
                  >
                    {shoppingLoadingId ===
                    player.id
                      ? "SALVANDO..."
                      : shoppingListIds.has(
                          player.id
                        )
                      ? "✓ NA LISTA — REMOVER"
                      : "🛒 ADICIONAR À LISTA"}
                  </button>
                  {/* VALOR */}
                  <div className="mt-4 border-t border-zinc-800 pt-3">
                    <div className="text-[12px] font-black uppercase text-red-400">
                      Valor
                    </div>
                    <div className="mt-1 text-[13px] font-medium text-red-300">
                      {formatMoney(
                        player.value
                      )}
                    </div>
                  </div>
                </div>
              )
            )}
          </div>
        )}
        {/* PAGINAÇÃO */}
        <div className="mt-6 flex items-center justify-between rounded-2xl border border-zinc-800 bg-zinc-900 p-3 shadow-lg">
          <button
            type="button"
            disabled={
              page === 1 ||
              loading
            }
            onClick={() =>
              setPage(
                (
                  current
                ) =>
                  Math.max(
                    1,
                    current -
                      1
                  )
              )
            }
            className="rounded-lg bg-zinc-800 px-5 py-2 text-sm font-bold text-zinc-200 hover:bg-zinc-700 disabled:opacity-40"
          >
            Anterior
          </button>
          <div className="text-sm font-semibold text-zinc-400">
            Página{" "}
            <span className="font-black text-white">
              {page}
            </span>
            {" "}de{" "}
            <span className="font-black text-white">
              {
                totalPages
              }
            </span>
          </div>
          <button
            type="button"
            disabled={
              page >=
                totalPages ||
              loading
            }
            onClick={() =>
              setPage(
                (
                  current
                ) =>
                  current +
                  1
              )
            }
            className="rounded-lg bg-zinc-800 px-5 py-2 text-sm font-bold text-zinc-200 hover:bg-zinc-700 disabled:opacity-40"
          >
            Próxima
          </button>
        </div>
      </div>
    </main>
  );
}
