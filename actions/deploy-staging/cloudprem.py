"""Update only the staging image parameters owned by the calling workflow."""

import json
import os
import subprocess

APP = "staging-eu-west-1-hosting-cloudprem"
GROUPS = {
    "membership": {
        "cloudprem": ("membership.image.tag", "membership.dex.image.tag"),
        "stargate": ("image.tag",),
    },
    "platform-ui": {
        "cloudprem": ("portal.image.tag", "console-v3.image.tag",
                      "console.image.tag", "ledger-ui.image.tag", "identity.image.tag"),
    },
}


def unique(items, key, value):
    matches = [(i, item) for i, item in enumerate(items) if item.get(key) == value]
    if len(matches) != 1:
        raise ValueError(f"Expected exactly one {key}={value}")
    return matches[0]


def image_patch(sources, group, tag):
    if not tag:
        raise ValueError("Missing image tag")
    ops = []
    for chart, names in GROUPS[group].items():
        i, source = unique(sources, "chart", chart)
        root = f"/spec/sources/{i}"
        ops.append({"op": "test", "path": root + "/chart", "value": chart})
        for name in names:
            j, param = unique(source["helm"]["parameters"], "name", name)
            path = f"{root}/helm/parameters/{j}"
            ops.append({"op": "test", "path": path, "value": param.copy()})
            if param["value"] != tag:
                ops.append({"op": "replace", "path": path + "/value", "value": tag})
    return ops


def verify(app, group, tag):
    state = app["status"]["operationState"]
    if state["phase"] != "Succeeded":
        raise RuntimeError("Cloudprem sync did not succeed")
    for label, obj in (("desired", app["spec"]), ("synced", state["syncResult"])):
        if any(op["op"] == "replace" for op in image_patch(obj["sources"], group, tag)):
            raise RuntimeError(f"Unexpected {label} image tags for {group}, expected {tag}")


def deploy(group, tag):
    def cli(command, *args):
        return subprocess.check_output([
            "argocd", "--server=argocd.internal.formance.cloud", "--grpc-web",
            "app", command, APP, *args,
        ], text=True)

    def wait():
        cli("wait", "--operation", "--timeout", "180")

    wait()
    app = json.loads(cli("get", "-o", "json"))
    ops = image_patch(app["spec"]["sources"], group, tag)
    if any(op["op"] == "replace" for op in ops):
        cli("patch", "--type", "json", "--patch", json.dumps(ops))
    wait()
    cli("sync")
    verify(json.loads(cli("get", "-o", "json")), group, tag)


if __name__ == "__main__":
    if os.environ["APP"] != APP:
        raise ValueError("Cloudprem groups require the staging Cloudprem application")
    os.environ["ARGOCD_AUTH_TOKEN"] = os.environ.pop("AUTH_TOKEN")
    deploy(os.environ["CLOUDPREM_GROUP"], os.environ["TAG"])
