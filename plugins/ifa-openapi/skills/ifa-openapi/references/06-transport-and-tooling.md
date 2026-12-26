# Module 6 — Transport, tooling and maintenance

## 6.1 How the endpoint is hosted

iFA Evolution is a .NET WPF application. At startup it loads the Prism modules listed in
`<install>\Bin\ApiServer.config` (client + implementation pairs for Project, Logic, View,
DeviceSystem, plus a request router). `FA.Platform.OpenApi.Server` — declared in
`<install>\Bin\iFA.dll.config` — hosts a Kestrel server inside the same process and maps the
implementation classes as gRPC services.

| Fact | Where it comes from |
| --- | --- |
| Listen address `127.0.0.1:9000` | `QuickProServerStartPort` in `Bin\iFA.dll.config`; confirmed by `netstat -ano` against the `iFA` process |
| HTTP/2 cleartext, no TLS | `Bin\Api\appsettings.json` sets `Kestrel:EndpointDefaults:Protocols = Http2`; a raw socket probe answers the HTTP/2 preface directly |
| No authentication | No auth interceptor is registered; `health` succeeds without credentials |
| gRPC reflection enabled | `Grpc.AspNetCore.Server.Reflection` is referenced; `health` uses it to list live services |
| Schema assemblies | `Bin\Api\FA.Platform.OpenApi.Protocol.dll`, `FA.View.OpenApi.Protocol.dll`, `FA.Logic.OpenApi.Protocol.dll` |

Because the server lives inside `iFA.exe`, the endpoint is only reachable while the IDE is running.

## 6.2 How `scripts/ifa-grpc.ps1` works

The client never uses generated code. For each invocation it:

1. loads `Google.Protobuf.dll` and the three protocol assemblies from the install directory;
2. reads every `FileDescriptor` out of the generated `*Reflection` classes by reflection — that is
   the same descriptor the server uses, so it always matches the installed build;
3. resolves the requested `Service/Method` to a `MethodDescriptor`;
4. converts JSON to the request message with `Google.Protobuf.JsonParser` and serializes it;
5. POSTs it as a gRPC frame over HTTP/2 with `Content-Type: application/grpc` and `TE: trailers`;
6. reads the `grpc-status` / `grpc-message` trailers (falling back to the header block for
   trailers-only responses);
7. parses the response with the message descriptor's `Parser` and prints it with
   `JsonFormatter` (default values included).

This means a schema change introduced by an iFA upgrade is picked up automatically — no
regeneration step, no version drift.

The wire frame is the standard gRPC one:

```
+--------+-------------------------------+---------------------------+
| 0x00   | 4-byte big-endian length      | protobuf message bytes    |
+--------+-------------------------------+---------------------------+
```

Calls are unary. The path is `/<proto.package>.<ServiceName>/<MethodName>`, for example
`/Project.v1.IProjectService/HasActiveProject`.

## 6.3 Calling the API from another language

The same wire protocol works from Python, Go, Node or C#: point a plain gRPC client at
`127.0.0.1:9000` with insecure credentials and use the **gRPC server reflection** to build the
stubs at runtime — no `.proto` files are needed. If you prefer static stubs, generate them from the
descriptors with:

```powershell
pwsh -File scripts/ifa-grpc.ps1 schema          # full proto dump
```

or re-extract with the helper:

```powershell
pwsh -NoProfile -File scripts/dump-descriptors.ps1 `
  -ApiDir 'D:\iFA Evolution\Bin\Api' -OutDir '.\out'
```

Example with `grpcurl` (any tool that speaks h2c and reflection will do):

```bash
grpcurl -plaintext -d '{}' 127.0.0.1:9000 Project.v1.IProjectService/HasActiveProject
```

## 6.4 Re-extracting the schema after an iFA upgrade

1. Locate the new install: `<install>\Bin\Api\FA.Platform.OpenApi.Protocol.dll`.
2. Run `scripts/dump-descriptors.ps1`. By default it writes `ifa_grpc_api.txt`,
   `ifa_grpc_methods.csv`, `07-method-index.md` and `08-message-catalog.md` into
   `skills/ifa-openapi/references/` (all listed in `.gitignore` so vendor-derived dumps are not
   committed to public repositories).
3. Once generated locally, `selftest` diffs `references/ifa_grpc_methods.csv` against a live dump
   to detect schema drift.
4. Run `pwsh -File scripts/ifa-grpc.ps1 health` and compare the live service list with the
   registered one. A service that is present in the assemblies but missing from the live list is
   not implemented — see module 5.
5. Inspect `07-method-index.md` / `08-message-catalog.md` locally after an iFA upgrade to see which
   RPCs or fields changed.

## 6.5 Troubleshooting

| Symptom | Diagnosis | Fix |
| --- | --- | --- |
| `Could not reach the iFA gRPC endpoint` | `iFA.exe` not running, or nothing listening on 9000 | Start iFA Evolution; confirm with `netstat -ano \| findstr :9000` |
| Port 9000 is listening but calls fail immediately | Another process grabbed the port, or the OpenAPI module failed to load | Check `health`; inspect `Bin\Logs\Business\Platform\*.db` |
| gRPC status 12 `UNIMPLEMENTED` | Service exists in the assemblies but is not registered | See module 5.2 |
| gRPC status 3 `INVALID_ARGUMENT` with a JSON parse error | A field name is wrong or a required field is missing | `describe <Message>` and use the exact names |
| HTTP 200, gRPC status 0, but `code != 0` | Business-level failure, not a transport failure | Read `message`; usually a missing id or no open project/PLC |
| Response is empty | Some RPCs return `BoolResponse` with all defaults | Pass nothing; the JSON formatter shows the defaults explicitly |
| `Cannot find an overload for "new"` / assembly load errors | Script run under Windows PowerShell 5.1 | Use `pwsh` (PowerShell 7+) |
| `describe` picks the wrong service | You passed a C# interface name (`FAGrpc.v1.…`) instead of the proto name | Use the names printed by `services` |

## 6.6 Safety and etiquette

- The endpoint is an unauthenticated local management interface. Never bind it to a public
  interface, never port-forward it, and never script it against a machine you are not working on.
- Treat `Delete*`, `Replace*`, `Upload*`, `Download*`, `Flash*`, `*License*`, `CloseProject` and
  `Import*` as destructive. Confirm with the user, and snapshot the solution folder first when the
  change is large.
- RPCs act on the live document the user is looking at. Avoid concurrent mutating calls, and
  re-read state after each mutation instead of assuming success.
- The IDE persists changes only on `Project.v1.IProjectService/Save`.
