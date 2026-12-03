// ===================================================================================================================
// Casos de `plan-check.mjs` (tarea 2.4 de `staging-host-iac`, design D9) con planes JSON sintéticos escritos en un
// directorio temporal. Cada plan lleva un valor centinela en sus atributos; ninguna salida puede contenerlo (el
// comprobador imprime solo direcciones de recursos y acciones, nunca valores).
//
// Uso: node infra/staging/terraform/script-tests/plan-check.test.mjs      (sale 0 si todos los casos dan lo esperado)
// ===================================================================================================================
import { spawnSync } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const script = resolve(here, "..", "plan-check.mjs");
const dir = mkdtempSync(join(tmpdir(), "plan-check-"));
process.on("exit", () => rmSync(dir, { recursive: true, force: true }));

const SENTINEL = "SENTINEL-VALUE-9f3a";

// --- Constructor de planes sintéticos ---------------------------------------------------------------------------------
const instanceValues = () => ({
  shape: "VM.Standard.A1.Flex",
  shape_config: [{ ocpus: 2, memory_in_gbs: 12 }],
  preserve_boot_volume: false,
  display_name: SENTINEL,
  source_details: [
    {
      source_type: "image",
      source_id: `ocid1.image.${SENTINEL}`,
      boot_volume_size_in_gbs: "50",
      boot_volume_vpus_per_gb: "10",
      is_preserve_boot_volume_enabled: false,
    },
  ],
});
const TYPES = [
  ["oci_identity_compartment", "staging"],
  ["oci_core_vcn", "staging"],
  ["oci_core_internet_gateway", "staging"],
  ["oci_core_route_table", "staging"],
  ["oci_core_subnet", "staging"],
  ["oci_core_security_list", "staging"],
  ["oci_core_default_security_list", "staging"],
  ["oci_core_public_ip", "staging"],
];
function basePlan() {
  const resources = TYPES.map(([type, name]) => ({
    address: `${type}.${name}`, mode: "managed", type, name, values: { display_name: SENTINEL },
  }));
  resources.push({ address: "oci_core_instance.staging", mode: "managed", type: "oci_core_instance", name: "staging", values: instanceValues() });
  const changes = resources.map((r) => ({
    address: r.address, mode: "managed", type: r.type, name: r.name,
    change: { actions: ["create"], before: null, after: r.values, after_unknown: {} },
  }));
  return {
    format_version: "1.2",
    planned_values: { root_module: { resources } },
    resource_changes: changes,
    resource_drift: [],
    configuration: {
      provider_config: { oci: { name: "oci", expressions: { disable_auto_retries: { constant_value: true }, region: { references: ["var.region"] } } } },
    },
  };
}
const change = (plan, address) => plan.resource_changes.find((c) => c.address === address);
const planned = (plan, address) => plan.planned_values.root_module.resources.find((r) => r.address === address);

// --- Ejecución --------------------------------------------------------------------------------------------------------
let n = 0;
let failed = 0;
function run(plan, args = []) {
  const file = join(dir, `plan-${n++}.json`);
  writeFileSync(file, JSON.stringify(plan));
  const r = spawnSync(process.execPath, [script, file, ...args], { encoding: "utf8" });
  return { code: r.status, out: `${r.stdout}${r.stderr}` };
}
function expect(name, plan, args, wantCode, wantText) {
  const { code, out } = run(plan, args);
  const problems = [];
  if (code !== wantCode) problems.push(`código ${code}, esperado ${wantCode}`);
  if (wantText && !out.includes(wantText)) problems.push(`la salida no menciona «${wantText}»`);
  if (out.includes(SENTINEL)) problems.push("la salida contiene un valor del plan");
  if (problems.length === 0) console.log(`ok   ${name}`);
  else { failed++; console.log(`FAIL ${name}: ${problems.join("; ")}`); console.log(out.split("\n").map((l) => `     | ${l}`).join("\n")); }
}
const apply = (mut) => { const p = basePlan(); mut(p); return p; };
const instAddr = "oci_core_instance.staging";

expect("accepts_create_only_plan", basePlan(), [], 0);

expect("rejects_delete", apply((p) => { change(p, instAddr).change.actions = ["delete"]; }), [], 1, `${instAddr}`);
expect("rejects_replace", apply((p) => { change(p, instAddr).change.actions = ["delete", "create"]; }), [], 1, "replace");
expect("rejects_replace_create_before_destroy", apply((p) => { change(p, instAddr).change.actions = ["create", "delete"]; }), [], 1, "replace");

const updateSource = (p) => {
  const c = change(p, instAddr).change;
  c.actions = ["update"];
  c.before = instanceValues();
  c.after = instanceValues();
  c.after.source_details[0].source_id = `ocid1.image.${SENTINEL}-NEW`;
};
expect("rejects_source_details_change_without_rebuild", apply(updateSource), [], 1, "source_details");
expect("allows_source_details_change_with_rebuild", apply(updateSource), ["--rebuild"], 0);
expect("accepts_update_without_source_details_change", apply((p) => {
  const c = change(p, instAddr).change; c.actions = ["update"]; c.before = instanceValues(); c.after = instanceValues();
}), [], 0);

expect("rejects_resource_type_outside_allowlist", apply((p) => {
  p.resource_changes.push({ address: "oci_core_volume.extra", mode: "managed", type: "oci_core_volume", name: "extra", change: { actions: ["create"], before: null, after: { display_name: SENTINEL }, after_unknown: {} } });
}), [], 1, "oci_core_volume");
expect("ignores_data_sources_in_the_allowlist", apply((p) => {
  p.resource_changes.push({ address: "data.oci_identity_availability_domains.ads", mode: "data", type: "oci_identity_availability_domains", name: "ads", change: { actions: ["read"], before: null, after: {}, after_unknown: {} } });
}), [], 0);

expect("rejects_shape_change", apply((p) => { planned(p, instAddr).values.shape_config[0].ocpus = 4; }), [], 1, "ocpus");
expect("rejects_memory_change", apply((p) => { planned(p, instAddr).values.shape_config[0].memory_in_gbs = 24; }), [], 1, "memory_in_gbs");
expect("rejects_other_shape", apply((p) => { planned(p, instAddr).values.shape = "VM.Standard.E4.Flex"; }), [], 1, "shape");
expect("rejects_vpus_other_than_10", apply((p) => { planned(p, instAddr).values.source_details[0].boot_volume_vpus_per_gb = "20"; }), [], 1, "boot_volume_vpus_per_gb");
expect("rejects_preserved_boot_volume", apply((p) => { planned(p, instAddr).values.source_details[0].is_preserve_boot_volume_enabled = true; }), [], 1, "is_preserve_boot_volume_enabled");
expect("rejects_preserve_boot_volume_top_level", apply((p) => { planned(p, instAddr).values.preserve_boot_volume = true; }), [], 1, "preserve_boot_volume");
expect("rejects_second_instance", apply((p) => {
  p.planned_values.root_module.resources.push({ address: "oci_core_instance.other", mode: "managed", type: "oci_core_instance", name: "other", values: instanceValues() });
}), [], 1, "instancia");
expect("rejects_no_instance", apply((p) => {
  p.planned_values.root_module.resources = p.planned_values.root_module.resources.filter((r) => r.address !== instAddr);
}), [], 1, "instancia");

expect("rejects_auto_retries_enabled", apply((p) => { p.configuration.provider_config.oci.expressions.disable_auto_retries = { constant_value: false }; }), [], 1, "disable_auto_retries");
expect("rejects_auto_retries_missing", apply((p) => { delete p.configuration.provider_config.oci.expressions.disable_auto_retries; }), [], 1, "disable_auto_retries");
expect("rejects_retries_config_file", apply((p) => { p.configuration.provider_config.oci.expressions.retries_config_file = { constant_value: "x" }; }), [], 1, "retries_config_file");

// Plan --refresh-only con deriva de source_details en `resource_drift` y sin acciones en `resource_changes` (C2).
const refreshPlan = () => {
  const p = basePlan();
  for (const c of p.resource_changes) c.change.actions = ["no-op"];
  const before = instanceValues(); const after = instanceValues();
  after.source_details[0].source_id = `ocid1.image.${SENTINEL}-DRIFT`;
  p.resource_drift = [{ address: instAddr, mode: "managed", type: "oci_core_instance", name: "staging", change: { actions: ["update"], before, after } }];
  return p;
};
expect("accepts_refresh_only_with_source_drift", refreshPlan(), ["--refresh-only"], 0);
expect("rejects_refresh_only_with_real_changes", apply((p) => { Object.assign(p, refreshPlan()); change(p, "oci_core_vcn.staging").change.actions = ["update"]; }), ["--refresh-only"], 1, "refresh-only");

const govPlan = (action) => {
  const p = basePlan();
  const values = { display_name: SENTINEL };
  p.resource_changes.push({ address: "oci_limits_quota.staging[0]", mode: "managed", type: "oci_limits_quota", name: "staging", index: 0, change: { actions: action, before: values, after: action[0] === "delete" ? null : values, after_unknown: {} } });
  return p;
};
expect("rejects_delete_of_governance_resource_without_flag", govPlan(["delete"]), [], 1, "oci_limits_quota.staging");
expect("allows_delete_of_governance_resource_with_flag", govPlan(["delete"]), ["--allow-delete", "oci_limits_quota.staging"], 0);
expect("rejects_allow_delete_outside_governance", govPlan(["delete"]), ["--allow-delete", "oci_core_instance.staging"], 2, "governance");
expect("rejects_allow_delete_for_another_address", govPlan(["delete"]), ["--allow-delete", "oci_limits_quota.otra"], 1, "oci_limits_quota.staging");
expect("rejects_instance_delete_even_with_governance_flag", apply((p) => { change(p, instAddr).change.actions = ["delete"]; }), ["--allow-delete", "oci_limits_quota.staging"], 1, instAddr);

console.log(`casos: ${n}, fallos: ${failed}`);
process.exit(failed === 0 ? 0 : 1);
