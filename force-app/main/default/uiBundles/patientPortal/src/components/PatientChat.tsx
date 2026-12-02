/**
 * Enhanced Chat v2, signed in as the patient.
 *
 * Enhanced Chat is Salesforce's own chat window: the Agentforce Voice button
 * in it only exists there, which is why the portal embeds it instead of
 * drawing its own chat. This component loads the deployment's bootstrap.js,
 * then proves who the patient is before the first message:
 *
 *   1. POST /portal/chat-token (as the signed-in patient) returns the chat's
 *      settings and a short-lived JWT whose sub is the patient's User Id.
 *   2. On onEmbeddedMessagingReady, userVerificationAPI.setIdentityToken
 *      hands Messaging that JWT. Messaging checks it against the keyset that
 *      holds the signing certificate's public key, so the conversation is a
 *      verified one, and the Patient Portal Agent's actions read only this
 *      patient's account (PortalIdentityService.forMessagingSession).
 *   3. When the token expires mid-chat, Messaging fires
 *      onEmbeddedMessagingIdentityTokenExpired and a fresh one is set.
 *   4. On sign-out, clearSession ends the verified session in this browser.
 *
 * Renders nothing itself: the chat button is injected by bootstrap.js. When
 * the script can't load, or Enhanced Chat never says it is ready (the usual
 * causes: the deployment not published, or the portal's origin missing from
 * Setup -> CORS), the patient sees a plain note instead of nothing, and the
 * console names the setup to check (scripts/check-portal-chat.sh checks it).
 */
import { useEffect } from "react";
import { startChat, type ChatStart } from "../api/portal/portalApi";
import type { WindowWithCwcProperties } from "../types/chat";

/** How long Enhanced Chat may take to draw its button before the note shows. */
export const CHAT_READY_TIMEOUT_MS = 20_000;
export const CHAT_DID_NOT_START =
	"The care assistant could not start. If you need help, press the call button by your bed.";

/** Admin detail for the console only: the patient never reads setting names. */
function logSetupHint(reason: string, siteUrl: string) {
	console.warn(
		`[patient chat] ${reason}. Check: the Embedded Service deployment is published; ` +
			`Setup -> CORS lists ${window.location.origin}; the chat site URL ${siteUrl} is right. ` +
			"Run scripts/check-portal-chat.sh <org>, then reload in a private window (docs/TROUBLESHOOTING.md, Patient portal).",
	);
}

interface PatientChatProps {
	/** Only a signed-in patient gets a chat. */
	signedIn: boolean;
	language?: string;
	onUnavailable?: (message: string) => void;
}

export function PatientChat({ signedIn, language = "en_US", onUnavailable }: PatientChatProps) {
	useEffect(() => {
		if (!signedIn || typeof window === "undefined") return;
		const win = window as WindowWithCwcProperties;
		let cancelled = false;

		const setToken = (chat: ChatStart) => {
			if (chat.token && win.embeddedservice_bootstrap) {
				win.embeddedservice_bootstrap.userVerificationAPI.setIdentityToken({
					identityTokenType: "JWT",
					identityToken: chat.token,
				});
			}
		};
		let first: ChatStart | null = null;
		let watchdog: ReturnType<typeof setTimeout> | undefined;
		const onReady = () => {
			clearTimeout(watchdog);
			// The token fetched to start the chat, unless it is about to expire.
			if (first?.expiresAt && first.expiresAt * 1000 > Date.now() + 30_000) {
				setToken(first);
				return;
			}
			startChat().then((fresh) => !cancelled && setToken(fresh));
		};
		const onExpired = () => {
			startChat().then((fresh) => !cancelled && setToken(fresh));
		};

		startChat()
			.then((chat) => {
				if (cancelled) return;
				first = chat;
				if (!chat.enabled || !chat.orgId || !chat.deploymentName || !chat.siteUrl || !chat.scrtUrl) {
					onUnavailable?.(chat.message ?? "The care assistant is not available right now.");
					return;
				}
				window.addEventListener("onEmbeddedMessagingReady", onReady);
				window.addEventListener("onEmbeddedMessagingIdentityTokenExpired", onExpired);

				const fail = (reason: string) => {
					clearTimeout(watchdog);
					if (cancelled) return;
					logSetupHint(reason, chat.siteUrl!);
					onUnavailable?.(CHAT_DID_NOT_START);
				};
				const init = () => {
					if (cancelled) return;
					const bootstrap = win.embeddedservice_bootstrap;
					if (!bootstrap) {
						fail("The chat script loaded but defined no embeddedservice_bootstrap");
						return;
					}
					watchdog = setTimeout(
						() => fail(`Enhanced Chat was not ready after ${CHAT_READY_TIMEOUT_MS / 1000} s`),
						CHAT_READY_TIMEOUT_MS,
					);
					try {
						bootstrap.settings.language = language;
						bootstrap.init(chat.orgId!, chat.deploymentName!, chat.siteUrl!, { scrt2URL: chat.scrtUrl! });
					} catch (e) {
						fail(`embeddedservice_bootstrap.init failed: ${e instanceof Error ? e.message : String(e)}`);
					}
				};
				const src = `${chat.siteUrl}/assets/js/bootstrap.min.js`;
				const existing = document.querySelector<HTMLScriptElement>(`script[src="${src}"]`);
				if (existing) {
					if (win.embeddedservice_bootstrap) init();
					else existing.addEventListener("load", init, { once: true });
					return;
				}
				const script = document.createElement("script");
				script.type = "text/javascript";
				script.src = src;
				script.addEventListener("load", init, { once: true });
				script.addEventListener("error", () => fail(`The chat script ${src} did not load`), { once: true });
				document.body.appendChild(script);
			})
			.catch(() => !cancelled && onUnavailable?.("The care assistant is not available right now."));

		return () => {
			cancelled = true;
			clearTimeout(watchdog);
			window.removeEventListener("onEmbeddedMessagingReady", onReady);
			window.removeEventListener("onEmbeddedMessagingIdentityTokenExpired", onExpired);
		};
	}, [signedIn, language, onUnavailable]);

	return null;
}

/** Ends the verified chat session in this browser; call before signing out. */
export async function endPatientChat(): Promise<void> {
	const win = window as WindowWithCwcProperties;
	try {
		await win.embeddedservice_bootstrap?.userVerificationAPI.clearSession();
	} catch {
		/* no chat was started */
	}
}

export default PatientChat;
