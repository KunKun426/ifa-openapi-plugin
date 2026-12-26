# Third-Party Notices & Non-Affiliation

## Non-Affiliation / Trademark Notice

This repository is an **independent, unofficial open-source project**. It is not affiliated with,
sponsored by, or endorsed by **Shenzhen Inovance Technology Co., Ltd. (深圳市汇川技术股份有限公司)**.

`Inovance`, `汇川技术`, `iFA Evolution`, `IT9000`, and related product names are trademarks or
registered trademarks of their respective owners. They are referenced strictly for compatibility
and interoperability description.

## Excluded Proprietary Materials

To respect vendor copyright, this open-source distribution **does not include**:

- Official Inovance PDF manuals or extracted full-text caches (`references/help/ifa.tsv*`,
  `references/help/it9000.tsv*`, `references/help/ifa-outline.tsv*`);
- Verbatim manual chapter extracts (`references/12-ifa-help-index.md`,
  `references/14-hmi-run-and-simulation.md`, `references/15-hmi-system-functions.md`,
  `references/16-hmi-events-and-animation.md`, and the manual prose previously inside
  `references/13-hmi-control-catalogue.md`);
- Runtime fault-code tables extracted from the official manual (`assets/fault-codes.tsv*`);
- Generated protocol dumps derived from Inovance's installed `.NET` protocol assemblies
  (`references/07-method-index.md`, `references/08-message-catalog.md`,
  `references/ifa_grpc_methods.csv`, `references/ifa_grpc_api.txt`).

### Regenerating Local Protocol References

Users with a licensed local installation of iFA Evolution can generate the protocol references
locally on their own machine (these paths are listed in `.gitignore` so they are not committed):

```powershell
pwsh -NoProfile -File plugins/ifa-openapi/scripts/dump-descriptors.ps1
```

If iFA Evolution is installed somewhere other than `D:\iFA Evolution`, pass `-ApiDir` or set
`$env:IFA_OPENAPI_API_DIR` first.

## Included Interoperability Assets

- `skills/ifa-openapi/assets/error-codes.tsv`: numeric API business codes observed during live
  testing, paired with original troubleshooting guidance written for this project.
- `skills/ifa-openapi/references/help/element-types.tsv` and the table in
  `skills/ifa-openapi/references/13-hmi-control-catalogue.md`: control `EleType` identifier
  mappings empirically observed by placing toolbox controls on a blank test screen.
- `skills/ifa-openapi/assets/blank-page/` and
  `skills/ifa-openapi/assets/element-templates/templates.json`: structural JSON templates captured
  from an empty screen and blank toolbox controls for interoperability page generation. No vendor
  application binaries, documentation prose, or user project data are included.
- At runtime, `scripts/ifa-grpc.ps1` dynamically loads `Google.Protobuf.dll` and the protocol
  assemblies directly from the **user's own** local iFA Evolution installation. No vendor DLLs are
  redistributed here.
