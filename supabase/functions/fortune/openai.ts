// OpenAI 폴백 — Claude 호출이 실패했을 때(크레딧 소진, 장애, 키 누락)만 쓴다.
//
// 프롬프트는 `claude.ts`의 fortune-v4를 그대로 재사용한다. 폴백이라고 형식·소재·최근 운세 회피
// 규칙이 달라지면 같은 사용자가 날마다 다른 결의 글을 받게 된다. 모델만 바뀐다.
//
// 키는 `daily-quiz`와 같은 `OPENAI_API_KEY` secret. 응답 본문은 로그에 남기지 않는다.

import {
  type FortuneGeneration,
  type GenerateOptions,
  PROMPT_VERSION,
  buildSystemPrompt,
  buildUserPrompt,
  styleGuideFor,
} from "./claude.ts";

export const OPENAI_MODEL = "gpt-4o-mini";
/** daily_fortunes.model — 폴백으로 만든 row 표시. index.ts가 이 라벨도 당일 캐시 hit으로 인정한다. */
export const OPENAI_MODEL_LABEL = `${OPENAI_MODEL}:${PROMPT_VERSION}`;

export async function generateFortuneOpenAI(
  saju: Record<string, unknown>,
  daily: Record<string, unknown>,
  apiKey: string,
  opts: Pick<GenerateOptions, "recentTexts" | "seasonHint"> = {},
): Promise<FortuneGeneration> {
  const style = styleGuideFor(saju, daily);
  const userPrompt = buildUserPrompt(saju, daily, style, opts.recentTexts ?? [], opts.seasonHint ?? null);

  const resp = await fetch("https://api.openai.com/v1/chat/completions", {
    method: "POST",
    headers: {
      "Authorization": `Bearer ${apiKey}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({
      model: OPENAI_MODEL,
      messages: [
        { role: "system", content: buildSystemPrompt() },
        { role: "user", content: userPrompt },
      ],
      // Claude 전환 전(fortune-v2)에 쓰던 샘플링 값 그대로.
      temperature: 0.85,
      presence_penalty: 0.35,
      frequency_penalty: 0.35,
      max_tokens: 600,
    }),
  });
  if (!resp.ok) {
    const text = await resp.text();
    throw new Error(`HTTP ${resp.status}: ${text.slice(0, 200)}`);
  }
  const data = await resp.json();
  const text = data?.choices?.[0]?.message?.content;
  if (typeof text !== "string" || text.trim().length === 0) {
    throw new Error("empty_response");
  }
  return {
    text: text.trim(),
    model: typeof data?.model === "string" ? data.model : OPENAI_MODEL,
    stopReason: String(data?.choices?.[0]?.finish_reason ?? "unknown"),
    inputTokens: Number(data?.usage?.prompt_tokens) || 0,
    outputTokens: Number(data?.usage?.completion_tokens) || 0,
  };
}
