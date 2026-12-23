# Overlays

`k8s/base` holds the environment free manifests. Each directory here is one
environment and states only what differs: replica count, image tag, log level,
and a name prefix so two environments can share a cluster without colliding.

| Overlay | Replicas | Log level | Prefix |
| --- | --- | --- | --- |
| dev | 1 | debug | dev- |
| staging | 2 | info | staging- |

Render one before applying it:

```bash
kustomize build k8s/dev | kubeconform -strict -summary -output text -
```

Both overlays are rendered and validated in CI, so a patch that breaks a render
fails the build rather than the apply.
