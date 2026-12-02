import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, render } from "@testing-library/react";

const startChat = vi.fn();
vi.mock("../api/portal/portalApi", () => ({ startChat: () => startChat() }));

const { PatientChat, CHAT_DID_NOT_START, CHAT_READY_TIMEOUT_MS } = await import("./PatientChat");

const CHAT = {
	enabled: true,
	orgId: "00Dg7000001AbCd",
	deploymentName: "Patient_Portal_Chat",
	siteUrl: "https://acme.my.site.com/ESWPatientPortal1",
	scrtUrl: "https://acme.my.salesforce-scrt.com",
	token: "jwt",
	expiresAt: Math.floor(Date.now() / 1000) + 300,
};

type Win = Window & { embeddedservice_bootstrap?: unknown };

/** The chat script tag the component appended, after the token call settled. */
async function chatScript() {
	await act(async () => {});
	const script = document.querySelector<HTMLScriptElement>(`script[src="${CHAT.siteUrl}/assets/js/bootstrap.min.js"]`);
	expect(script).not.toBeNull();
	return script!;
}

describe("PatientChat when Enhanced Chat cannot start", () => {
	let warn: ReturnType<typeof vi.spyOn>;
	beforeEach(() => {
		vi.useFakeTimers();
		startChat.mockReset();
		startChat.mockResolvedValue(CHAT);
		warn = vi.spyOn(console, "warn").mockImplementation(() => {});
	});
	afterEach(() => {
		vi.useRealTimers();
		warn.mockRestore();
		delete (window as Win).embeddedservice_bootstrap;
		document.querySelectorAll("script").forEach((s) => s.remove());
	});

	function installBootstrap(init = vi.fn()) {
		(window as Win).embeddedservice_bootstrap = {
			settings: { language: "" },
			init,
			userVerificationAPI: { setIdentityToken: vi.fn(), clearSession: vi.fn() },
		};
		return init;
	}

	it("tells the patient when the button never becomes ready, and the admin why in the console", async () => {
		const onUnavailable = vi.fn();
		render(<PatientChat signedIn onUnavailable={onUnavailable} />);
		const script = await chatScript();
		const init = installBootstrap();
		script.dispatchEvent(new Event("load"));
		expect(init).toHaveBeenCalledWith(CHAT.orgId, CHAT.deploymentName, CHAT.siteUrl, { scrt2URL: CHAT.scrtUrl });

		act(() => vi.advanceTimersByTime(CHAT_READY_TIMEOUT_MS - 1));
		expect(onUnavailable).not.toHaveBeenCalled();
		act(() => vi.advanceTimersByTime(1));
		expect(onUnavailable).toHaveBeenCalledWith(CHAT_DID_NOT_START);
		expect(String(warn.mock.calls[0][0])).toContain("check-portal-chat.sh");
		// The patient never reads a setting name.
		expect(CHAT_DID_NOT_START).not.toMatch(/__c|CORS|ESW|deployment/i);
	});

	it("shows nothing extra when Enhanced Chat says it is ready", async () => {
		const onUnavailable = vi.fn();
		render(<PatientChat signedIn onUnavailable={onUnavailable} />);
		const script = await chatScript();
		installBootstrap();
		script.dispatchEvent(new Event("load"));
		act(() => {
			window.dispatchEvent(new Event("onEmbeddedMessagingReady"));
		});
		act(() => vi.advanceTimersByTime(CHAT_READY_TIMEOUT_MS * 2));
		expect(onUnavailable).not.toHaveBeenCalled();
	});

	it("tells the patient when the chat script does not load", async () => {
		const onUnavailable = vi.fn();
		render(<PatientChat signedIn onUnavailable={onUnavailable} />);
		const script = await chatScript();
		script.dispatchEvent(new Event("error"));
		expect(onUnavailable).toHaveBeenCalledWith(CHAT_DID_NOT_START);
	});

	it("tells the patient when init throws", async () => {
		const onUnavailable = vi.fn();
		render(<PatientChat signedIn onUnavailable={onUnavailable} />);
		const script = await chatScript();
		installBootstrap(
			vi.fn(() => {
				throw new Error("bad deployment");
			}),
		);
		script.dispatchEvent(new Event("load"));
		expect(onUnavailable).toHaveBeenCalledWith(CHAT_DID_NOT_START);
		expect(String(warn.mock.calls[0][0])).toContain("bad deployment");
	});

	it("stops watching after sign-out", async () => {
		const onUnavailable = vi.fn();
		const { unmount } = render(<PatientChat signedIn onUnavailable={onUnavailable} />);
		const script = await chatScript();
		installBootstrap();
		script.dispatchEvent(new Event("load"));
		unmount();
		act(() => vi.advanceTimersByTime(CHAT_READY_TIMEOUT_MS * 2));
		expect(onUnavailable).not.toHaveBeenCalled();
	});
});
