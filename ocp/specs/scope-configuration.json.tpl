{
  "name": "Containers OpenShift",
  "description": "Scope configuration for OpenShift clusters, where scopes are published under the apps domain the router answers for",
  "category": "scope-configurations",
  "icon": "mdi:server-network",
  "visible_to": [
    "{{ env.Getenv "NRN" }}"
  ],
  "allow_dimensions": true,
  "schema": {
    "type": "object",
    "required": [
      "networking"
    ],
    "properties": {
      "networking": {
        "type": "object",
        "order": 1,
        "title": "Networking",
        "required": [
          "domain_name"
        ],
        "properties": {
          "domain_name": {
            "type": "string",
            "order": 1,
            "title": "Domain name",
            "description": "Apps domain of the cluster (e.g. apps.example.com), under which scopes are published. The wildcard DNS record and certificate of the router must cover it."
          },
          "private_domain_name": {
            "type": "string",
            "order": 2,
            "title": "Private domain name",
            "description": "Domain used for scopes whose visibility is private. Left unset, private scopes take the private zone of a cloud provider the account holds, and otherwise fall back to the domain above."
          },
          "application_domain": {
            "type": "string",
            "enum": [
              "true",
              "false"
            ],
            "order": 3,
            "title": "Prefix scope domains with the account slug",
            "description": "Whether a scope's domain carries the account slug as a label. It adds a level to the domain (<scope>.<account>.<apps domain>), which the router's wildcard certificate does not cover.",
            "default": "false"
          }
        }
      }
    }
  }
}
