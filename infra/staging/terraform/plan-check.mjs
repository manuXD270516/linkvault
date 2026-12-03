#!/usr/bin/env node
// ===================================================================================================================
// plan-check.mjs: comprueba un plan de Terraform (`terraform show -json <plan>`) antes de aplicarlo (change
// `staging-host-iac`, design D9, capa 2; ADR-073). Lo ejecuta `tf.sh` en cada `plan` y en cada `apply`.
//
// Uso:
//   node plan-check.mjs <plan.json> [--rebuild] [--refresh-only] [--allow-delete <dirección>]...
//
//   --rebuild              permite que cambie `source_details` de la instancia (reconstrucción por Terraform, D8).
//   --refresh-only         el plan es de `plan --refresh-only`: solo se miran `resource_changes` (sin acciones) y la
//                          configuración; la deriva de `resource_drift` es justo lo que ese plan registra (C2).
//   --allow-delete <dir>   admite el `delete` de ese recurso; SOLO direcciones de recursos de governance.tf
//                          (oci_limits_quota.*, oci_budget_budget.*, oci_budget_alert_rule.*), una por opción.
//
// Falla (código 1) ante: cualquier `delete` o `replace` (salvo el delete admitido arriba); un cambio en
// `source_details` de la instancia sin --rebuild; un tipo de recurso fuera de la lista cerrada de D1; la configuración
// del proveedor sin `disable_auto_retries = true` (o con `retries_config_file`, que lo pisaría); y, sobre el valor
// planificado, cualquier cosa que no sea exactamente UNA `oci_core_instance` A1 Flex de 2 OCPU y 12 GB, con
// `boot_volume_vpus_per_gb` 10 y sin conservar el volumen de arranque. Código 2: uso incorrecto.
//
// Imprime SOLO direcciones de recursos, tipos y nombres de atributos: nunca valores del plan (OCID, IP, claves).
// ===================================================================================================================
import { readFileSync } from "node:fs";

const ALLOWED_TYPES = new Set([
  "oci_identity_compartment",
  "oci_core_vcn",
  "oci_core_internet_gateway",
  "oci_core_route_table",
  "oci_core_subnet",
  "oci_core_security_list",
  "oci_core_default_security_list",
  "oci_core_instance",
  "oci_core_public_ip",
  "oci_limits_quota",
  "oci_budget_budget",
  "oci_budget_alert_rule",
]);
const GOVERNANCE_ADDRESS = /^(oci_limits_quota|oci_budget_budget|oci_budget_alert_rule)\.[A-Za-z_][A-Za-z0-9_-]*$/;

function usage(msg) {
  process.stderr.write(`plan-check: ${msg}\n`);
  process.exit(2);
}

// --- Argumentos -------------------------------------------------------------------------------------------------------
const argv = process.argv.slice(2);
const file = argv.shift();
if (!file || file.startsWith("--")) usage("uso: plan-check.mjs <plan.json> [--rebuild] [--refresh-only] [--allow-delete <dirección>]...");
let rebuild = false;
let refreshOnly = false;
const allowDelete = new Set();
while (argv.length > 0) {
  const a = argv.shift();
  if (a === "--rebuild") rebuild = true;
  else if (a === "--refresh-only") refreshOnly = true;
  else if (a === "--allow-delete") {
    const addr = argv.shift();
    if (!addr || !GOVERNANCE_ADDRESS.test(addr)) {
      usage("--allow-delete solo acepta direcciones de recursos de governance.tf (oci_limits_quota.<n>, oci_budget_budget.<n>, oci_budget_alert_rule.<n>)");
    }
    allowDelete.add(addr);
  } else usage(`opción desconocida: ${a}`);
}

let plan;
try {
  plan = JSON.parse(readFileSync(file, "utf8"));
} catch {
  usage("no puedo leer el plan como JSON");
}

const problems = [];
const reject = (msg) => problems.push(msg);
const baseAddress = (addr) => addr.replace(/\[[^\]]*\]$/, "");

// --- Acciones ----------------------------------------------------------------------------------------------------------
const changes = Array.isArray(plan.resource_changes) ? plan.resource_changes : [];
const counts = {};
for (const rc of changes) {
  if (rc.mode === "data") continue;
  const actions = rc.change?.actions ?? [];
  const key = actions.join("+") || "sin-acciones";
  counts[key] = (counts[key] ?? 0) + 1;

  if (!ALLOWED_TYPES.has(rc.type)) reject(`${rc.address}: el tipo ${rc.type} no está en la lista cerrada de recursos (D1)`);

  const effective = actions.filter((a) => a !== "no-op" && a !== "read");
  if (refreshOnly && effective.length > 0) {
    reject(`${rc.address}: un plan --refresh-only no puede tener acciones (${actions.join(", ")})`);
    continue;
  }
  if (actions.includes("delete") && actions.includes("create")) {
    reject(`${rc.address}: reemplazo (replace: ${actions.join(", ")})`);
  } else if (actions.includes("delete")) {
    if (!allowDelete.has(baseAddress(rc.address))) reject(`${rc.address}: acción delete`);
  }
  if (rc.type === "oci_core_instance" && actions.includes("update") && !rebuild) {
    const before = JSON.stringify(rc.change?.before?.source_details ?? null);
    const after = JSON.stringify(rc.change?.after?.source_details ?? null);
    const unknown = rc.change?.after_unknown?.source_details;
    const unknownChange = Array.isArray(unknown) ? JSON.stringify(unknown).includes("true") : Boolean(unknown);
    if (before !== after || unknownChange) reject(`${rc.address}: cambia source_details (el disco) y no se pidió --rebuild`);
  }
}
for (const addr of allowDelete) {
  const present = changes.some((rc) => baseAddress(rc.address) === addr && (rc.change?.actions ?? []).includes("delete"));
  if (!present) reject(`${addr}: se pidió --allow-delete pero el plan no destruye ese recurso`);
}

// --- Valor planificado -------------------------------------------------------------------------------------------------
function collectResources(mod, out = []) {
  if (!mod) return out;
  for (const r of mod.resources ?? []) out.push(r);
  for (const child of mod.child_modules ?? []) collectResources(child, out);
  return out;
}
const planned = collectResources(plan.planned_values?.root_module).filter((r) => r.mode !== "data");
for (const r of planned) {
  if (!ALLOWED_TYPES.has(r.type)) reject(`${r.address}: el tipo ${r.type} no está en la lista cerrada de recursos (D1)`);
}
const instances = planned.filter((r) => r.type === "oci_core_instance");
if (instances.length > 1 || (instances.length === 0 && !refreshOnly)) {
  reject(`debe haber exactamente una instancia oci_core_instance en el plan (hay ${instances.length})`);
}
for (const inst of instances) {
  const v = inst.values ?? {};
  const src = Array.isArray(v.source_details) ? (v.source_details[0] ?? {}) : {};
  const cfg = Array.isArray(v.shape_config) ? (v.shape_config[0] ?? {}) : {};
  if (v.shape !== "VM.Standard.A1.Flex") reject(`${inst.address}: shape distinta de VM.Standard.A1.Flex`);
  if (Number(cfg.ocpus) !== 2) reject(`${inst.address}: ocpus distinto de 2`);
  if (Number(cfg.memory_in_gbs) !== 12) reject(`${inst.address}: memory_in_gbs distinto de 12`);
  if (String(src.boot_volume_vpus_per_gb) !== "10") reject(`${inst.address}: boot_volume_vpus_per_gb distinto de 10`);
  if (src.is_preserve_boot_volume_enabled !== false) reject(`${inst.address}: is_preserve_boot_volume_enabled no es false`);
  if (v.preserve_boot_volume !== false) reject(`${inst.address}: preserve_boot_volume no es false`);
}

// --- Configuración del proveedor (C1) ----------------------------------------------------------------------------------
const providers = Object.values(plan.configuration?.provider_config ?? {}).filter((p) => p?.name === "oci");
if (providers.length === 0) reject("la configuración del plan no tiene el proveedor oci");
for (const p of providers) {
  const expr = p.expressions ?? {};
  if (expr.disable_auto_retries?.constant_value !== true) reject("el proveedor oci no tiene disable_auto_retries = true");
  if (expr.retries_config_file !== undefined) reject("el proveedor oci declara retries_config_file, que pisaría disable_auto_retries");
}

// --- Resultado ---------------------------------------------------------------------------------------------------------
if (problems.length > 0) {
  process.stderr.write(`plan-check: RECHAZADO (${problems.length})\n`);
  for (const p of problems) process.stderr.write(`  - ${p}\n`);
  process.exit(1);
}
const summary = Object.entries(counts).map(([k, n]) => `${k}=${n}`).join(" ") || "sin cambios";
process.stdout.write(`plan-check: OK (${summary}${refreshOnly ? "; refresh-only" : ""}${rebuild ? "; --rebuild" : ""})\n`);
