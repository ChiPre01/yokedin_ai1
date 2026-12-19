import { DurableObject, WorkerEntrypoint } from "cloudflare:workers";
import {
  ACTIVE_STATUSES,
  ALARM_INTERVAL_MS,
  DEFAULT_INSTANCE_TYPE,
  LEASE_MS_START,
  SERVICE_NAME,
  SLOT_ALARM_INTERVAL_MS,
} from "./constants.js";
import { handleD1Gateway, handleR2Gateway, handleRequest, runTick } from "./core.js";
import { jsonResponse } from "./http.js";
import { D1Store } from "./store.js";

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function randomToken() {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, "0")).join("");
}

/**
 * D1 gateway: runs in the Worker runtime with the D1/R2 bindings and is only
 * reachable through the container's outbound HTTP intercept. The container
 * authenticates with a per-slot token that never reaches the Flutter client.
 */
export class RenderD1Gateway extends WorkerEntrypoint {
  async fetch(request) {
    return handleD1Gateway(request, this.env, this.ctx.props);
  }
}

/** R2 gateway for input asset downloads and multipart output uploads. */
export class RenderR2Gateway extends WorkerEntrypoint {
  async fetch(request) {
    return handleR2Gateway(request, this.env, this.ctx.props);
  }
}

/**
 * One slot owns one Container instance. A fixed pool of these Durable Objects
 * bounds concurrency; D1 remains the authoritative job store. The slot's alarm
 * re-dispatches an assigned job if the container was stopped or restarted.
 */
export class RenderSlot extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.slotId = ctx.id.toString();
    this.starting = null;
  }

  async getGatewayToken() {
    let token = await this.ctx.storage.get("gatewayToken");
    if (typeof token !== "string" || token.length < 32) {
      token = randomToken();
      await this.ctx.storage.put("gatewayToken", token);
    }
    return token;
  }

  async ensureContainer() {
    const container = this.ctx.container;
    if (!container) throw new Error("No container is configured for RenderSlot");
    if (container.running) return;

    if (this.starting) {
      await this.starting;
      return;
    }
    this.starting = (async () => {
      const token = await this.getGatewayToken();
      await container.interceptOutboundHttp(
        "render-d1.internal",
        this.ctx.exports.RenderD1Gateway({
          props: { slotId: this.slotId, token },
        }),
      );
      await container.interceptOutboundHttp(
        "render-r2.internal",
        this.ctx.exports.RenderR2Gateway({
          props: { slotId: this.slotId, token },
        }),
      );
      const maxSeconds = Number(this.env.RENDER_MAX_RENDER_SECONDS || 1800);
      container.start({
        image: container.images.renderer,
        instance: this.env.RENDER_INSTANCE_TYPE || DEFAULT_INSTANCE_TYPE,
        enableInternet: false,
        env: {
          RENDER_CLOUD_MODE: "1",
          RENDER_AUTH_MODE: "none",
          RENDER_SLOT_NAME: this.slotId,
          RENDER_SLOT_TOKEN: token,
          RENDER_D1_GATEWAY: "http://render-d1.internal",
          RENDER_R2_GATEWAY: "http://render-r2.internal",
          RENDER_DATA_DIR: "/data",
          RENDER_MAX_CONCURRENCY: "1",
          RENDER_MAX_UPLOAD_MB: "64",
          RENDER_MAX_DOWNLOAD_MB: "32",
          RENDER_MAX_RENDER_SECONDS: String(maxSeconds),
          RENDER_LOG_LEVEL: "info",
        },
      });
      await container.setInactivityTimeout(30000);
      this.ctx.waitUntil(
        container
          .monitor()
          .then(() => console.log(`render-slot ${this.slotId}: container exited`))
          .catch((error) =>
            console.error(`render-slot ${this.slotId}: container stopped`, error),
          ),
      );
    })();
    try {
      await this.starting;
    } finally {
      this.starting = null;
    }
  }

  async waitHealthy(timeoutMs = 90000) {
    const container = this.ctx.container;
    if (!container) throw new Error("No container is configured for RenderSlot");
    const port = container.getTcpPort(8080);
    const deadline = Date.now() + timeoutMs;
    let lastError = "container did not answer /health";
    while (Date.now() < deadline) {
      if (!container.running) throw new Error("Container stopped while starting");
      try {
        const response = await port.fetch("http://container/health", {
          method: "GET",
        });
        if (response.ok) return;
        lastError = `health returned ${response.status}`;
      } catch (error) {
        lastError = String(error);
      }
      await sleep(1000);
    }
    throw new Error(`Container was not ready in time: ${lastError}`);
  }

  async sendJob(jobId) {
    await this.ensureContainer();
    await this.waitHealthy();
    const token = await this.getGatewayToken();
    const port = this.ctx.container.getTcpPort(8080);
    const response = await port.fetch("http://container/internal/jobs", {
      method: "POST",
      headers: {
        "Content-Type": "application/json",
        "x-render-slot-token": token,
      },
      body: JSON.stringify({ jobId }),
    });
    if (!response.ok) {
      const text = await response.text().catch(() => "");
      throw new Error(`Container refused job ${jobId}: ${response.status} ${text.slice(0, 200)}`);
    }
  }

  async cancelContainer(jobId) {
    const container = this.ctx.container;
    if (!container?.running) return;
    try {
      const token = await this.getGatewayToken();
      const port = container.getTcpPort(8080);
      await port.fetch(
        `http://container/internal/jobs/${encodeURIComponent(jobId)}/cancel`,
        {
          method: "POST",
          headers: { "x-render-slot-token": token },
        },
      );
    } catch (error) {
      console.error("container cancel failed", error);
    }
  }

  async fetch(request) {
    const url = new URL(request.url);
    if (url.pathname === "/status" && request.method === "GET") {
      return jsonResponse({
        ok: true,
        slotId: this.slotId,
        running: Boolean(this.ctx.container?.running),
        activeJobId: (await this.ctx.storage.get("activeJobId")) || "",
      });
    }
    if (url.pathname === "/kick" && request.method === "POST") {
      let body;
      try {
        body = await request.json();
      } catch {
        return jsonResponse({ ok: false, detail: "invalid JSON" }, 400);
      }
      if (!body?.jobId) return jsonResponse({ ok: false, detail: "jobId is required" }, 400);
      await this.ctx.storage.put("activeJobId", String(body.jobId));
      await this.ctx.storage.setAlarm(Date.now() + 100);
      return jsonResponse({ ok: true });
    }
    if (url.pathname === "/cancel" && request.method === "POST") {
      let body;
      try {
        body = await request.json();
      } catch {
        return jsonResponse({ ok: false, detail: "invalid JSON" }, 400);
      }
      if (!body?.jobId) return jsonResponse({ ok: false, detail: "jobId is required" }, 400);
      this.ctx.waitUntil(this.cancelContainer(String(body.jobId)));
      return jsonResponse({ ok: true });
    }
    return jsonResponse({ detail: "not found" }, 404);
  }

  async alarm() {
    const activeJobId = await this.ctx.storage.get("activeJobId");
    if (typeof activeJobId !== "string" || !activeJobId) return;
    try {
      const job = await this.env.RENDER_DB
        .prepare("SELECT id, status, slot FROM renders WHERE id = ?")
        .bind(activeJobId)
        .first();
      if (
        !job ||
        job.slot !== this.slotId ||
        !ACTIVE_STATUSES.includes(job.status)
      ) {
        await this.ctx.storage.delete("activeJobId");
        return;
      }
      await this.sendJob(activeJobId);
    } catch (error) {
      console.error(`render-slot ${this.slotId}: dispatch failed`, error);
    }
    await this.ctx.storage.setAlarm(Date.now() + SLOT_ALARM_INTERVAL_MS);
  }
}

/**
 * Coordinates the fixed slot pool and scheduled maintenance. D1 is still the
 * source of truth: this object only claims queued rows, requeues interrupted
 * jobs and calls the R2 cleanup path. Its alarm is a backup for the cron.
 */
export class RenderCoordinator extends DurableObject {
  constructor(ctx, env) {
    super(ctx, env);
    this.queue = Promise.resolve();
  }

  tickInternal() {
    const run = async () => {
      const store = new D1Store(this.env.RENDER_DB);
      const result = await runTick(
        this.env,
        store,
        this.env.RENDER_BUCKET,
        Date.now(),
      );
      await this.ctx.storage.setAlarm(Date.now() + ALARM_INTERVAL_MS);
      return result;
    };
    this.queue = this.queue.then(run, run);
    return this.queue;
  }

  async fetch(request) {
    const url = new URL(request.url);
    if (url.pathname === "/kick" && request.method === "POST") {
      this.ctx.waitUntil(
        this.tickInternal().catch((error) =>
          console.error("coordinator kick failed", error),
        ),
      );
      return jsonResponse({ ok: true });
    }
    if (url.pathname === "/tick" && request.method === "POST") {
      try {
        const result = await this.tickInternal();
        return jsonResponse({ ok: true, ...result });
      } catch (error) {
        console.error("coordinator tick failed", error);
        return jsonResponse({ ok: false, detail: "maintenance failed" }, 500);
      }
    }
    return jsonResponse({ detail: "not found" }, 404);
  }

  async alarm() {
    try {
      await this.tickInternal();
    } catch (error) {
      console.error("coordinator alarm failed", error);
      await this.ctx.storage.setAlarm(Date.now() + ALARM_INTERVAL_MS);
    }
  }
}

export default {
  async fetch(request, env, ctx) {
    return handleRequest(request, env, ctx);
  },

  async scheduled(event, env, ctx) {
    const stub = env.RENDER_COORDINATOR.get(
      env.RENDER_COORDINATOR.idFromName("coordinator"),
    );
    const promise = stub
      .fetch(new Request("https://coordinator/tick", { method: "POST" }))
      .catch((error) => console.error("scheduled render tick failed", error));
    ctx.waitUntil(promise);
  },
};

export { LEASE_MS_START, SERVICE_NAME };
