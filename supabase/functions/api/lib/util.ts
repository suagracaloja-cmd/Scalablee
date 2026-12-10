/** Erro com status HTTP (as rotas convertem em resposta JSON). */
export class HttpError extends Error {
  constructor(public status: number, message: string) {
    super(message);
  }
}

// Utilitários puros (sem dependências externas) — usados pelas ferramentas e pelos testes.
export const brl = (n: number) => new Intl.NumberFormat("pt-BR", { style: "currency", currency: "BRL" }).format(n || 0);

export function isoDate(d: Date) {
  return d.toISOString().slice(0, 10);
}

export function addDays(d: Date, n: number) {
  const x = new Date(d);
  x.setUTCDate(x.getUTCDate() + n);
  return x;
}

export const norm = (t: string) => t.toLowerCase().normalize("NFD").replace(/[̀-ͯ]/g, "");
/**
 * Mensagens de paciente que sempre passam pela equipe, independentemente do que a IA decidir.
 * Devolve o motivo, ou null quando a IA pode avaliar sozinha. Só aumenta o controle humano, nunca reduz.
 */
export function motivoAprovacaoObrigatoria(texto: string): string | null {
  const t = norm(texto);
  if (/\b(marcar|marcacao|marque|marquei|remarc\w*|desmarc\w*|agendar|agende|agendamento|reagend\w*|cancel\w*|encaix\w*)\b/.test(t)
    || /\b(tem|quero|queria|preciso de|consigo) (um |uma )?(horario|vaga)\b/.test(t))
    return "Pedido de marcação, remarcação ou cancelamento";
  if (/\b(desconto|reembolso|estorno|reclam\w*|procon)\b/.test(t)) return "Desconto, reembolso ou reclamação";
  if (/\b(dor|dores|doendo|febre|sangr\w*|urgente|urgencia|emergencia|remedio|alergia|meu exame|resultado do exame)\b/.test(t))
    return "Assunto de saúde: a equipe responde";
  return null;
}

export const sum = (a: { amount: number | string }[]) => a.reduce((x, y) => x + Number(y.amount), 0);
export const fmtDate = (iso: string) => iso.slice(0, 10).split("-").reverse().join("/");
export const pct = (a: number, b: number) => (b ? Math.round(((a - b) / b) * 1000) / 10 : null);

export type Range = { de: string; ate: string; rotulo: string };

/** Converte um período nomeado (ou datas) em intervalo [de, ate] e o intervalo anterior equivalente. */
export function resolvePeriod(periodo?: string, de?: string, ate?: string, today = new Date()): { atual: Range; anterior: Range } {
  const t = isoDate(today);
  const day = (n: number) => isoDate(addDays(new Date(t + "T12:00:00Z"), n));
  const ym = (y: number, m: number) => new Date(Date.UTC(y, m, 1));
  const y = Number(t.slice(0, 4));
  const m = Number(t.slice(5, 7)) - 1;
  let atual: Range;
  if (de && ate) atual = { de, ate, rotulo: `${fmtDate(de)} a ${fmtDate(ate)}` };
  else {
    switch (periodo) {
      case "hoje":
        atual = { de: t, ate: t, rotulo: "hoje" };
        break;
      case "ontem":
        atual = { de: day(-1), ate: day(-1), rotulo: "ontem" };
        break;
      case "7d":
        atual = { de: day(-6), ate: t, rotulo: "últimos 7 dias" };
        break;
      case "30d":
        atual = { de: day(-29), ate: t, rotulo: "últimos 30 dias" };
        break;
      case "90d":
        atual = { de: day(-89), ate: t, rotulo: "últimos 90 dias" };
        break;
      case "mes_anterior": {
        const a = ym(y, m - 1);
        const b = new Date(Date.UTC(y, m, 0));
        atual = { de: isoDate(a), ate: isoDate(b), rotulo: "mês anterior" };
        break;
      }
      case "ano":
        atual = { de: `${y}-01-01`, ate: t, rotulo: "este ano" };
        break;
      default:
        atual = { de: isoDate(ym(y, m)), ate: t, rotulo: "este mês" };
    }
  }
  // Período anterior com o mesmo tamanho (para "este mês": mesmo intervalo de dias do mês anterior)
  const len = Math.round((Date.parse(atual.ate) - Date.parse(atual.de)) / 86400000) + 1;
  let anterior: Range;
  if (!de && (periodo === undefined || periodo === "mes")) {
    const a = ym(y, m - 1);
    const b = addDays(a, len - 1);
    anterior = { de: isoDate(a), ate: isoDate(b), rotulo: "mesmo período do mês anterior" };
  } else {
    const b = addDays(new Date(atual.de + "T12:00:00Z"), -1);
    anterior = { de: isoDate(addDays(b, -(len - 1))), ate: isoDate(b), rotulo: "período anterior" };
  }
  return { atual, anterior };
}

// ---------- Validação de entradas (todas as rotas) ----------

export const isUuid = (v: unknown): v is string => typeof v === "string" && /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);

/** Lê o corpo JSON e garante que é um objeto (nunca lista, número ou nulo). */
export async function lerJson(req: Request): Promise<Record<string, unknown>> {
  const body = await req.json().catch(() => ({}));
  return body && typeof body === "object" && !Array.isArray(body) ? (body as Record<string, unknown>) : {};
}

/** Texto opcional: se vier, precisa ser texto e caber no limite. Devolve sem espaços nas pontas. */
export function textoOpcional(v: unknown, campo: string, max: number): string | undefined {
  if (v === undefined || v === null) return undefined;
  if (typeof v !== "string") throw new HttpError(400, `${campo}: valor inválido.`);
  const t = v.trim();
  if (t.length > max) throw new HttpError(400, `${campo}: use no máximo ${max} caracteres.`);
  return t;
}

/** Valor que precisa estar numa lista fechada. */
export function umDe<T extends string>(v: unknown, opcoes: readonly T[], campo: string): T {
  if (typeof v !== "string" || !(opcoes as readonly string[]).includes(v)) throw new HttpError(400, `${campo}: valor inválido.`);
  return v as T;
}

/**
 * Telefone do paciente no formato do WhatsApp (só números, com 55). Vazio → null.
 * Recusa números incompletos como "123" (mesma regra da tela e do banco).
 */
export function telefoneBR(texto: unknown): string | null {
  const t = typeof texto === "string" ? texto.trim() : "";
  let d = t.replace(/\D/g, "");
  if (!d) return null;
  const erro = "Telefone inválido: use DDD + número (ex.: 11 91234-5678).";
  if (t.startsWith("+") && !d.startsWith("55")) {
    if (d.length >= 8 && d.length <= 15) return d;
    throw new Error(erro);
  }
  if (d.startsWith("0") && (d.length === 11 || d.length === 12)) d = d.slice(1);
  if ((d.length === 12 || d.length === 13) && d.startsWith("55")) d = d.slice(2);
  if (d.length !== 10 && d.length !== 11) throw new Error(erro);
  if (!/^[1-9]{2}$/.test(d.slice(0, 2))) throw new Error(erro);
  if (d.length === 11 && d[2] !== "9") throw new Error(erro);
  if (d.length === 10 && !/[2-5]/.test(d[2])) throw new Error(erro);
  return "55" + d;
}
