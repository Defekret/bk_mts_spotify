import argparse
import hashlib
import json
import os
import re
import shutil
import subprocess
import tempfile
import zipfile
from pathlib import Path

import yaml

from capacity import check_capacity

ROOT = Path(__file__).resolve().parents[1]
CACHE = ROOT / ".dz4-cache"
PLATFORM = Path("infra/platform")
CHART = Path("deploy/music-platform")
K8S = "1.34.0"
K8S_SCHEMAS = (
    "https://raw.githubusercontent.com/yannh/kubernetes-json-schema/"
    "d1c4696e4196b30341bd6831f1eaead0585ce936/"
    "{{.NormalizedKubernetesVersion}}-standalone{{.StrictSuffix}}/{{.ResourceKind}}{{.KindSuffix}}.json"
)
ARGO = "https://raw.githubusercontent.com/argoproj/argo-cd/v2.13.3/manifests/crds"


class ManifestLoader(getattr(yaml, "CSafeLoader", yaml.SafeLoader)):
    pass


ManifestLoader.add_constructor("tag:yaml.org,2002:value", ManifestLoader.construct_scalar)


def run(*args, capture=False):
    result = subprocess.run(args, check=True, stdout=subprocess.PIPE if capture else None)
    if capture:
        return result.stdout


def download(name, url, checksum):
    path = CACHE / name
    if not path.exists():
        print("Downloading", name, flush=True)
        run("curl", "-fsSL", "--retry", "3", url, "-o", path)
    with path.open("rb") as f:
        digest = hashlib.file_digest(f, "sha256").hexdigest()
    if digest != checksum:
        path.unlink()
        raise ValueError(f"Bad SHA-256 for {name}")
    return path


def windows_tools():
    tools = [
        ("https://get.helm.sh/helm-v3.16.4-windows-amd64.zip", "windows-amd64/helm.exe",
         "9bb114c12e530a7129fd3d78fc1784e813dd7a6e29e5f9b5af8bc83fd1066d36"),
        ("https://github.com/yannh/kubeconform/releases/download/v0.6.7/kubeconform-windows-amd64.zip",
         "kubeconform.exe", "450a561ae833cbd1fc41201f7ebb64395c56e7d01e2dc954332143bff81277a3"),
        ("https://github.com/prometheus/prometheus/releases/download/v3.0.1/prometheus-3.0.1.windows-amd64.zip",
         "prometheus-3.0.1.windows-amd64/promtool.exe",
         "6edc3f9f2f1d6e7e9066d4ef33aa0c425aa0a078517ad341631a720b382b20eb"),
    ]
    bin_dir = CACHE / "bin"
    bin_dir.mkdir(exist_ok=True)
    for url, member, checksum in tools:
        archive = download(url.split("/")[-1], url, checksum)
        with zipfile.ZipFile(archive) as z, z.open(member) as src:
            with (bin_dir / Path(member).name).open("wb") as dst:
                shutil.copyfileobj(src, dst)
    os.environ["PATH"] = str(bin_dir) + os.pathsep + os.environ["PATH"]


def charts(work):
    archive = download(
        "istio-1.31.3-win.zip",
        "https://github.com/istio/istio/releases/download/1.31.3/istio-1.31.3-win.zip",
        "91a00b04e1d18bafb7b2eeae48e8e71bba0d7658ba690bc837c5eff0be5d2fad",
    )
    with zipfile.ZipFile(archive) as z:
        z.extractall(work, [f for f in z.namelist() if f.startswith("istio-1.31.3/manifests/charts/")])
    istio = work / "istio-1.31.3/manifests/charts"
    stack = download(
        "kube-prometheus-stack-67.7.0.tgz",
        "https://github.com/prometheus-community/helm-charts/releases/download/"
        "kube-prometheus-stack-67.7.0/kube-prometheus-stack-67.7.0.tgz",
        "94d153d60a56cc9a61294a2eac0a1b5aa4da751016ab532d9dfff2c054c48d32",
    )
    return istio, stack


def documents(path):
    return [doc for doc in yaml.load_all(path.read_bytes(), Loader=ManifestLoader) if doc]


def strict(schema):
    if isinstance(schema, list):
        for item in schema:
            strict(item)
    elif isinstance(schema, dict):
        if (schema.get("type") == "object" and "properties" in schema
                and not schema.get("x-kubernetes-preserve-unknown-fields")):
            schema.setdefault("additionalProperties", False)
        for child in schema.values():
            strict(child)


def schemas(crds, directory):
    source = download(
        "apiextensions.json",
        f"https://raw.githubusercontent.com/kubernetes/kubernetes/v{K8S}/api/openapi-spec/v3/"
        "apis__apiextensions.k8s.io__v1_openapi.json",
        "e67d9d38b1cd5d7e74181275586105f58c5ac0d364f619dfe1dd2d63f11a2eb4",
    )
    components = json.loads(source.read_bytes())["components"]
    strict(components)
    crd_schema = {
        "$ref": "#/components/schemas/io.k8s.apiextensions-apiserver.pkg.apis.apiextensions.v1.CustomResourceDefinition",
        "components": components,
    }
    api = directory / "apiextensions.k8s.io"
    api.mkdir()
    (api / "customresourcedefinition_v1.json").write_text(json.dumps(crd_schema), encoding="utf-8")
    for doc in crds:
        if doc["kind"] != "CustomResourceDefinition":
            continue
        spec = doc["spec"]
        group = directory / spec["group"]
        group.mkdir(exist_ok=True)
        for version in spec["versions"]:
            if version["served"]:
                schema = version["schema"]["openAPIV3Schema"]
                strict(schema)
                schema["components"] = components
                schema["properties"].update({
                    "apiVersion": {"const": spec["group"] + "/" + version["name"]},
                    "kind": {"const": spec["names"]["kind"]},
                    "metadata": {"$ref": "#/components/schemas/io.k8s.apimachinery.pkg.apis.meta.v1.ObjectMeta"},
                })
                name = spec["names"]["kind"].lower() + "_" + version["name"] + ".json"
                (group / name).write_text(json.dumps(schema), encoding="utf-8")


def render(folder, name, chart, namespace, values=None):
    options = ["--namespace", namespace, "--kube-version", K8S]
    if values:
        options.extend(["-f", values])
    run("helm", "lint", chart, *options)
    path = folder / f"{name}.yaml"
    path.write_bytes(run("helm", "template", name, chart, "--include-crds", *options, capture=True))
    return documents(path)


def check_routes(app):
    for doc in app:
        if doc["kind"] != "VirtualService":
            continue
        name = doc["metadata"]["name"]
        service = "gateway" if name == "music-platform" else name.removeprefix("mesh-")
        paths = documents(Path(f"api/{service}.openapi.yaml"))[0]["paths"]
        routes = doc["spec"]["http"]
        expected = {}
        for path, methods in paths.items():
            sample = re.sub(r"\{[^}]+\}", "123", path.replace("{kind}", "track"))
            for method, operation in methods.items():
                expected[operation["operationId"]] = (method.upper(), sample)
        if len(routes) != len(expected) or {r["name"] for r in routes} != expected.keys():
            raise ValueError(f"{name}: routes do not match OpenAPI operations")
        for route in routes:
            method, path = expected[route["name"]]
            match = route["match"][0]
            uri = match["uri"]
            if (match["method"]["exact"] != method or
                    not (uri.get("exact") == path or re.fullmatch(uri.get("regex", ""), path)) or
                    route["retries"]["attempts"] != 0):
                raise ValueError(f"{name}: invalid match or retries for {method} {path}")


def check_delivery(env, ingress, app):
    gateway = next(d["spec"] for d in app if d["kind"] == "Gateway")
    pods = next(d["spec"]["template"] for d in ingress if d["kind"] == "Deployment")
    labels = pods["metadata"]["labels"]
    monitor = documents(Path("monitoring/scrape/ingress/gateway.yaml"))[0]
    for selector in (gateway["selector"], monitor["spec"]["selector"]["matchLabels"]):
        if not selector or not selector.items() <= labels.items():
            raise ValueError(f"Ingress labels do not match {selector}")
    project, release, _, metrics = documents(Path(f"deploy/argocd/{env}.yaml"))
    allowed = {(r["group"], r["kind"]) for r in project["spec"]["namespaceResourceWhitelist"]}
    for doc in app:
        if (doc["apiVersion"].rpartition("/")[0], doc["kind"]) not in allowed:
            raise ValueError(f"AppProject does not allow {doc['kind']}")
    sources = release["spec"]["sources"] + [metrics["spec"]["source"]]
    revisions = {s["targetRevision"] for s in sources}
    if len(revisions) != 1 or (env == "prod" and "main" in revisions):
        raise ValueError(f"Check Argo CD revisions: {revisions}")
    for source in sources:
        if not Path(source["path"]).is_dir():
            raise ValueError(f"Missing Argo CD path {source['path']}")


def checks(env, folder, releases, argo, placement):
    print("Checking", env, flush=True)
    istio, stack = releases
    base = render(folder, "istio-base", istio / "base", "istio-system")
    istiod = render(folder, "istiod", istio / "istio-control/istio-discovery", "istio-system",
                    PLATFORM / f"istiod-values-{env}.yaml")
    ingress = render(folder, "istio-ingress", istio / "gateway", "istio-system",
                     PLATFORM / f"gateway-values-{env}.yaml")
    monitoring = render(folder, "kube-prometheus-stack", stack, "monitoring",
                        PLATFORM / f"monitoring-values-{env}.yaml")
    app = render(folder, "music-platform", CHART, f"music-{env}", CHART / f"values-{env}.yaml")
    check_routes(app)
    check_rules(folder / "rules", [d for d in monitoring if d["kind"] == "PrometheusRule"])
    kinds = {d["spec"]["names"]["kind"] for d in monitoring if d["kind"] == "CustomResourceDefinition"}
    if not {"Prometheus", "PodMonitor", "ServiceMonitor", "PrometheusRule"} <= kinds:
        raise ValueError("Missing Prometheus Operator CRDs")
    if not any(d["kind"] == "Deployment" and d["metadata"]["name"] == "kube-prometheus-stack-operator"
               for d in monitoring):
        raise ValueError("No Prometheus Operator Deployment")
    prom = next(d["spec"] for d in monitoring if d["kind"] == "Prometheus")
    if prom["retention"] != ("35d" if env == "prod" else "24h"):
        raise ValueError("Unexpected retention")
    for selector in ["podMonitorSelector", "ruleSelector"]:
        if prom[selector]["matchLabels"] != {"release": "kube-prometheus-stack"}:
            raise ValueError(selector)
    check_delivery(env, ingress, app)
    check_capacity(env, app, ingress + istiod, monitoring, placement)
    schemas(base + monitoring + argo, folder)
    run("kubeconform", "-strict", "-summary", "-kubernetes-version", K8S,
        "-cache", CACHE, "-schema-location", folder.relative_to(ROOT).as_posix() + "/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json",
        "-schema-location", K8S_SCHEMAS, *folder.glob("*.yaml"), f"deploy/argocd/{env}.yaml", "monitoring")


def check_rules(work, rules):
    work.mkdir()
    targets = []
    for doc in rules:
        name = doc["metadata"]["name"]
        target = work / (name + ".rules.yaml")
        target.write_text(yaml.safe_dump(doc["spec"], allow_unicode=True), encoding="utf-8")
        if name == "kube-prometheus-stack-kube-apiserver-availability.rules":
            run("promtool", "check", "rules", "--lint=none", target)
        else:
            targets.append(target)
    run("promtool", "check", "rules", "--lint-fatal", *targets)


def main():
    os.chdir(ROOT)
    CACHE.mkdir(exist_ok=True)
    parser = argparse.ArgumentParser(description="Проверка ДЗ 3 и 4 без запуска кластера")
    parser.add_argument("--windows-tools", action="store_true",
                        help="скачать Helm, kubeconform и promtool для Windows x64")
    parser.add_argument("--placement", action="store_true", help="показать размещение по узлам")
    args = parser.parse_args()
    if args.windows_tools:
        windows_tools()
    run("helm", "version", "--short")
    run("kubeconform", "-v")
    run("promtool", "--version")
    run("terraform", "version")
    for directory in ("infra/terraform", "infra/platform"):
        tf = ["terraform", "-chdir=" + directory]
        run(*tf, "fmt", "-recursive", "-check")
        run(*tf, "init", "-backend=false", "-input=false", "-lockfile=readonly")
        run(*tf, "validate")
        for env in ("dev", "prod"):
            run(*tf, "test", f"-var-file=envs/{env}.tfvars")
    with tempfile.TemporaryDirectory(dir=CACHE) as temp:
        work = Path(temp)
        rules = [doc for path in Path("monitoring/rules").glob("*.yaml") for doc in documents(path)]
        check_rules(work / "rules", rules)
        test = shutil.copy("scripts/listening.test.yaml", work / "rules")
        run("promtool", "test", "rules", test)
        releases = charts(work)
        argo = []
        for kind, checksum in [
            ("application", "69377c0f0308b610beee247d7d5352dfd9a2947c00a2ebf29ec0282101b23cd5"),
            ("appproject", "d9a63cb9a12ef66bbf4e811c94fbaa3922af00ed7bb3af791e85dcd7337ffe4c"),
        ]:
            name = kind + "-crd.yaml"
            argo.extend(documents(download(name, f"{ARGO}/{name}", checksum)))
        for env in ("dev", "prod"):
            folder = work / env
            folder.mkdir()
            checks(env, folder, releases, argo, args.placement)


if __name__ == "__main__":
    main()
