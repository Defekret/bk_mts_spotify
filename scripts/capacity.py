from collections import Counter
from dataclasses import dataclass


@dataclass(frozen=True)
class Pod:
    name: str
    cpu: int
    memory: int
    count: int


def cpu(value):
    value = str(value)
    return int(value[:-1]) if value.endswith("m") else int(value) * 1000


def memory(value):
    if value.endswith("Mi"):
        return int(value[:-2])
    if value.endswith("Gi"):
        return int(value[:-2]) * 1024
    raise ValueError(f"Expected Mi or Gi, got {value}")


def workloads(app, prod):
    deployments = {d["metadata"]["name"]: d["spec"] for d in app if d["kind"] == "Deployment"}
    scaling = {d["spec"]["scaleTargetRef"]["name"]: d["spec"] for d in app
               if d["kind"] == "HorizontalPodAutoscaler"}
    budgets = {d["metadata"]["name"]: d["spec"] for d in app if d["kind"] == "PodDisruptionBudget"}
    if len(deployments) != 9 or deployments.keys() != scaling.keys() or (prod and budgets.keys() != scaling.keys()):
        raise ValueError("Expected nine deployments with HPA and production PDB")
    for name, spec in deployments.items():
        template = spec["template"]
        proxy = template["metadata"]["annotations"]
        main = template["spec"]["containers"][0]
        requests = main["resources"]["requests"]
        hpa = scaling[name]
        if "replicas" in spec or not 1 <= hpa["minReplicas"] <= hpa["maxReplicas"]:
            raise ValueError(f"Invalid HPA ownership or bounds for {name}")
        if prod:
            pdb = budgets[name]
            labels = template["metadata"]["labels"]
            if (pdb["maxUnavailable"] != 1 or hpa["minReplicas"] < 3 or
                    not pdb["selector"]["matchLabels"].items() <= labels.items()):
                raise ValueError(f"Invalid disruption budget for {name}")
        yield Pod(name, cpu(requests["cpu"]) + cpu(proxy["sidecar.istio.io/proxyCPU"]),
                  memory(requests["memory"]) + memory(proxy["sidecar.istio.io/proxyMemory"]),
                  hpa["maxReplicas"])


def platform(deployments, monitoring):
    for doc in deployments + monitoring:
        if doc["kind"] == "Deployment":
            spec = doc["spec"]
            container = spec["template"]["spec"]["containers"][0]
            requests = container["resources"]["requests"]
            yield Pod(doc["metadata"]["name"], cpu(requests["cpu"]), memory(requests["memory"]),
                      spec.get("replicas", 1))
            if doc["metadata"]["name"] == "kube-prometheus-stack-operator":
                args = dict(a.split("=", 1) for a in container["args"] if "=" in a)
                reload_cpu = cpu(args["--config-reloader-cpu-request"])
                reload_memory = memory(args["--config-reloader-memory-request"])
    for doc in monitoring:
        if doc["kind"] in ("Prometheus", "Alertmanager"):
            spec = doc["spec"]
            requests = spec["resources"]["requests"]
            yield Pod(doc["kind"], cpu(requests["cpu"]) + reload_cpu,
                      memory(requests["memory"]) + reload_memory, spec["replicas"])


def placement(pods, zones, nodes_per_zone, capacity, verbose):
    nodes = [[[] for _ in range(nodes_per_zone)] for _ in range(zones)]

    def used_cpu(node):
        return sum(p.cpu for p in node)

    def used_memory(node):
        return sum(p.memory for p in node)

    for pod in sorted(pods, key=lambda p: (-p.cpu, -p.memory, p.name)):
        order = sorted(nodes, key=lambda zone: sum(map(used_cpu, zone)))
        for i in range(pod.count):
            zone = order[i % zones]
            node = min(zone, key=lambda n: (used_cpu(n), used_memory(n)))
            node.append(pod)
            if used_cpu(node) > capacity[0] or used_memory(node) > capacity[1]:
                raise ValueError(f"Not enough capacity for {pod.name} in {zones} zones")
    all_nodes = [n for zone in nodes for n in zone]
    print(f"{zones} x {nodes_per_zone} nodes, total {sum(map(used_cpu, all_nodes))}m / "
          f"{sum(map(used_memory, all_nodes))}Mi, per-node maxima "
          f"{max(map(used_cpu, all_nodes))}m / {max(map(used_memory, all_nodes))}Mi")
    if verbose:
        for az, zone in enumerate(nodes, 1):
            for index, node in enumerate(zone, 1):
                counts = Counter(p.name for p in node)
                print(f"  AZ{az}-{index}: {used_cpu(node)}m {used_memory(node)}Mi",
                      ", ".join(f"{name} x{n}" for name, n in counts.items()))


def check_capacity(env, app, istio, monitoring, verbose):
    prod = env == "prod"
    apps = list(workloads(app, prod))
    pods = apps + list(platform(istio, monitoring))
    if prod:
        playback = next(p for p in apps if p.name == "playback")
        pods.append(Pod("canary", playback.cpu, playback.memory, 1))
        pods.append(Pod("system", 500, 1024, 3))
        for zones in (3, 2):
            placement(pods, zones, 13, (30000, 120 * 1024), verbose)
    else:
        pods.append(Pod("system", 500, 1024, 2))
        placement(pods, 2, 1, (3500, 14 * 1024), verbose)
