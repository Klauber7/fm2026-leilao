type Line = readonly [depth: number, lanes: readonly number[]];

const center = [60];
const pair = [44, 76];
const widePair = [20, 100];
const wideThree = [20, 60, 100];
const narrowThree = [35, 60, 85];
const four = [17, 44, 76, 103];
const backFour: Line = [44, four];
const backThree: Line = [44, narrowThree];
const wingBacks: Line = [65, widePair];
const holdingPair: Line = [72, pair];
const frontPair: Line = [157, pair];
const striker: Line = [162, center];

const formations: Record<string, readonly Line[]> = {
  "4-2-3-1": [backFour, holdingPair, [123, wideThree], striker],
  "4-3-3": [backFour, [72, center], [101, pair], [130, widePair], striker],
  "4-2-4": [backFour, holdingPair, [131, widePair], frontPair],
  "5-2-3": [backThree, wingBacks, [78, pair], [130, widePair], striker],
  "5-3-2": [backThree, wingBacks, [73, center], [102, pair], frontPair],
  "5-2-2-1": [backThree, wingBacks, [78, pair], [123, pair], striker],
  "5-2-1-2": [backThree, wingBacks, [78, pair], [123, center], frontPair],
  "4-4-2 losango": [backFour, [72, center], [97, pair], [122, center], frontPair],
  "4-4-2": [backFour, [96, four], frontPair],
  "4-2-2-2": [backFour, holdingPair, [115, pair], frontPair],
  "3-4-2-1": [backThree, [82, four], [123, pair], striker],
  "4-2-2-2 md mo": [backFour, holdingPair, [126, pair], frontPair],
};

export default function FormationMap({ formation }: { formation: string | null }) {
  const label = formation?.trim();
  if (!label) return <p className="text-sm text-zinc-400">Não informada</p>;

  const key = label.toLowerCase().match(/^\d+(?:-\d+)+(?: losango| md mo(?= sem extremos))?/)?.[0];
  const lines = key ? formations[key] : undefined;
  return (
    <figure className="w-full max-w-56">
      {lines && (
        <svg
          viewBox="0 0 180 120"
          role="img"
          aria-label={`Mapa da formação ${label}`}
          className="mt-1 block w-full rounded border border-emerald-100/60"
        >
          <rect width="180" height="120" fill="#10483d" />
          <g fill="none" stroke="#a7d5c4" strokeOpacity=".45">
            <path d="M90 0v120 M0 30h25v60H0 M180 30h-25v60h25 M0 46h8v28H0 M180 46h-8v28h8" />
            <circle cx="90" cy="60" r="13" />
          </g>
          <circle cx="15" cy="60" r="5.2" fill="#facc15" stroke="#092d27" />
          {lines.flatMap(([depth, lanes]) =>
            lanes.map((lane) => (
              <circle key={`${depth}-${lane}`} cx={depth} cy={lane} r="5.2" fill="#4ade50" stroke="#092d27" />
            ))
          )}
        </svg>
      )}
      <figcaption className="mt-1 text-xs font-semibold text-zinc-300">{label}</figcaption>
    </figure>
  );
}
