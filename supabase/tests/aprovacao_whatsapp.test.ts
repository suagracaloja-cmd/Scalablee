// Rodar: node --experimental-transform-types --test supabase/tests/aprovacao_whatsapp.test.ts
import { test } from "node:test";
import assert from "node:assert/strict";
import { motivoAprovacaoObrigatoria as m } from "../functions/api/lib/util.ts";

const exigem = [
  "Quero marcar uma consulta", "Posso remarcar para sexta?", "preciso desmarcar", "Quero cancelar meu horário",
  "Dá para agendar amanhã?", "Tem horário na quinta?", "queria uma vaga hoje", "consigo um horário cedo?",
  "Tem desconto à vista?", "quero reembolso", "vou fazer uma reclamação", "Estou com dor forte", "meu filho está com febre",
  "É URGENTE", "posso tomar esse remédio?", "saiu o resultado do exame?",
];
const livres = [
  "Oi, bom dia!", "Qual o endereço de vocês?", "Vocês aceitam pix?", "Qual o valor da consulta?",
  "Que horas vocês abrem?", "Obrigada!", "Vocês atendem por convênio?",
];

test("mensagens sensíveis sempre exigem aprovação", () => {
  for (const t of exigem) assert.ok(m(t), t);
});
test("perguntas simples continuam podendo ser respondidas pela IA", () => {
  for (const t of livres) assert.equal(m(t), null, t);
});
