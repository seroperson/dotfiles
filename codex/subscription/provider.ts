import type { ExtensionAPI, ProviderModelConfig } from "@earendil-works/pi-coding-agent";

type ChatModel = Extract<ProviderModelConfig, { type?: "chat" }>;

export default function (pi: ExtensionAPI) {
	const baseUrl = process.env.CODEX_SUBSCRIPTION_URL;
	const apiKey = process.env.CODEX_SUBSCRIPTION_API_KEY;
	const models = process.env.CODEX_SUBSCRIPTION_MODELS;
	if (!baseUrl || !apiKey || !models) return;
	const catalog: ChatModel[] = JSON.parse(models);
	pi.registerProvider("codex-subscription", {
		baseUrl: `${baseUrl}/v1`,
		api: "openai-responses",
		apiKey,
		models: catalog.map((model) => ({
			...model,
			compat: { supportsMidConvoSystemMessages: true, ...model.compat },
		})),
	});
}
