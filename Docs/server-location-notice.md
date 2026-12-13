# PrivateRoom client and relay source locations

The iOS client remains in this public repository under its existing [license](../LICENSE). The technical repository and target names still contain SecureChat and PrivateChat; the product is PrivateRoom.

The relay source, deployment configuration and operator runbooks are maintained separately in the private repository `bigbadboy1010/securechat-server-private`. Access to that repository does not establish access to a deployment host or permission to expose operational files. Production credentials, device-admission lists, packet state, private logs and recovery material do not belong in this public client repository.

Repository visibility is not a cryptographic security boundary. PrivateRoom's authentication depends on verified identity keys, signed requests and the implemented authorization checks. Keeping relay source private does not by itself prevent impersonation or make message encryption secure. The previous comparisons with other projects' repository visibility have been removed.

Each repository's own license governs its source. This location notice adds no new restriction to the public client license and makes no licensing claim about an independently implemented relay. Compatibility and supported product configurations are separate questions.

For the current client requirements, read [Relay compatibility for 1.5.3](RELAY-1.5.3-COMPATIBILITY.md). Historical endpoint documents remain linked for context and are explicitly dated. Operator deployment and recovery steps stay in the private infrastructure repository.
