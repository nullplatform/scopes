{{- /* VISIBILITY_OPTIONS: the visibility options the create form offers, a comma-separated list of
       public and internal (default public,internal). Each item is trimmed and case-insensitive, private
       aliases internal and empty items are skipped. A single option removes the Visibility selector from the
       form and becomes the default, so new scopes always get it. The schema keeps accepting both values:
       existing scopes keep a valid visibility. An unknown value or a list with no option left fails the
       render, so a typo never hides or exposes an option. */ -}}
{{- $allowed := coll.Slice "public" "internal" -}}
{{- $options := coll.Slice -}}
{{- range env.Getenv "VISIBILITY_OPTIONS" | strings.TrimSpace | conv.Default "public,internal" | strings.Split "," -}}
{{- $option := . | strings.TrimSpace | strings.ToLower -}}
{{- if eq $option "private" }}{{ $option = "internal" }}{{ end -}}
{{- if and (ne $option "") (not (coll.Has $allowed $option)) -}}
{{- test.Fail (printf "VISIBILITY_OPTIONS: unknown visibility %q in %q (allowed: public, internal, private)" (strings.TrimSpace .) (env.Getenv "VISIBILITY_OPTIONS")) -}}
{{- end -}}
{{- if and (ne $option "") (not (coll.Has $options $option)) }}{{ $options = $options | coll.Append $option }}{{ end -}}
{{- end -}}
{{- if eq (len $options) 0 -}}
{{- test.Fail (printf "VISIBILITY_OPTIONS: no visibility in %q (allowed: public, internal, private)" (env.Getenv "VISIBILITY_OPTIONS")) -}}
{{- end -}}
{{- /* DEFAULT_VISIBILITY: default visibility of new scopes, public or internal. Unset or empty means internal,
       or the only option when VISIBILITY_OPTIONS leaves one. Trimmed and case-insensitive; private aliases
       internal (the default UI label). Anything else, or a value VISIBILITY_OPTIONS hides, fails the render
       so a typo never silently becomes public. */ -}}
{{- $visibility := env.Getenv "DEFAULT_VISIBILITY" | strings.TrimSpace | strings.ToLower -}}
{{- if eq $visibility "private" }}{{ $visibility = "internal" }}{{ end -}}
{{- if eq $visibility "" -}}
{{- $visibility = "internal" -}}
{{- if eq (len $options) 1 }}{{ $visibility = index $options 0 }}{{ end -}}
{{- end -}}
{{- if not (coll.Has $allowed $visibility) -}}
{{- test.Fail (printf "DEFAULT_VISIBILITY: unknown visibility %q (allowed: public, internal, private)" (env.Getenv "DEFAULT_VISIBILITY")) -}}
{{- end -}}
{{- if not (coll.Has $options $visibility) -}}
{{- test.Fail (printf "DEFAULT_VISIBILITY: %q is not one of the VISIBILITY_OPTIONS %q" (strings.TrimSpace (env.Getenv "DEFAULT_VISIBILITY")) (env.Getenv "VISIBILITY_OPTIONS")) -}}
{{- end -}}
{{- /* VISIBILITY_PUBLIC_LABEL, VISIBILITY_INTERNAL_LABEL: the form label of each visibility option (default
       Internet and Private). Only the text changes: the stored value is still public or internal. Trimmed;
       empty means the default. Written as a JSON string, so any character is safe. */ -}}
{{- $publicLabel := env.Getenv "VISIBILITY_PUBLIC_LABEL" | strings.TrimSpace | conv.Default "Internet" -}}
{{- $internalLabel := env.Getenv "VISIBILITY_INTERNAL_LABEL" | strings.TrimSpace | conv.Default "Private" -}}
{
  "available_actions": [
    "create-scope",
    "delete-scope",
    "start-initial",
    "start-blue-green",
    "finalize-blue-green",
    "rollback-deployment",
    "delete-deployment",
    "switch-traffic",
    "set-desired-instance-count",
    "pause-autoscaling",
    "resume-autoscaling",
    "restart-pods",
    "kill-instance",
    "diagnose-deployment",
    "diagnose-scope"
  ],
  "assignable_to": "any",
  "attributes": {
   "schema":{
      "type":"object",
      "required":[
         "ram_memory",
         "ram_memory_limit",
         "visibility",
         "autoscaling",
         "health_check",
         "scaling_type",
         "cpu_millicores",
         "cpu_millicores_limit",
         "fixed_instances",
         "scheduled_stop",
         "additional_ports",
         "main_http_port",
         "protocol",
         "continuous_delivery",
         "service_to_service_name"
      ],
      "uiSchema":{
         "type":"VerticalLayout",
         "elements":[
            {
               "type":"Control",
               "label":"RAM Memory",
               "scope":"#/properties/ram_memory"
            },
{{- if gt (len $options) 1 }}
            {
               "type":"Control",
               "label":"Visibility",
               "scope":"#/properties/visibility",
               "options":{
                  "format":"radio"
               }
            },
{{- end }}
            {
               "type":"Categorization",
               "options":{
                  "collapsable":{
                     "label":"ADVANCED",
                     "collapsed":true
                  }
               },
               "elements":[
                  {
                     "type":"Category",
                     "label":"Resources",
                     "elements":[
                        {
                           "type":"Control",
                           "label":"CPU Millicores",
                           "scope":"#/properties/cpu_millicores"
                        },
                        {
                           "type":"Control",
                           "label":"CPU Millicores Limit",
                           "scope":"#/properties/cpu_millicores_limit"
                        },
                        {
                           "type":"Control",
                           "label":"RAM Memory Limit",
                           "scope":"#/properties/ram_memory_limit"
                        }
                     ]
                  },
                  {
                     "type":"Category",
                     "label":"Size & Scaling",
                     "elements":[
                        {
                           "type":"Control",
                           "scope":"#/properties/scaling_type"
                        },
                        {
                           "rule":{
                              "effect":"SHOW",
                              "condition":{
                                 "scope":"#/properties/scaling_type",
                                 "schema":{
                                    "enum":[
                                       "fixed"
                                    ]
                                 }
                              }
                           },
                           "type":"Control",
                           "scope":"#/properties/fixed_instances"
                        },
                        {
                           "rule":{
                              "effect":"SHOW",
                              "condition":{
                                 "scope":"#/properties/scaling_type",
                                 "schema":{
                                    "enum":[
                                       "auto"
                                    ]
                                 }
                              }
                           },
                           "type":"Group",
                           "label":"Autoscaling Settings",
                           "elements":[
                              {
                                 "type":"Control",
                                 "scope":"#/properties/autoscaling/properties/min_replicas"
                              },
                              {
                                 "type":"Control",
                                 "scope":"#/properties/autoscaling/properties/max_replicas"
                              },
                              {
                                 "type":"Control",
                                 "scope":"#/properties/autoscaling/properties/target_cpu_utilization"
                              },
                              {
                                 "type":"Control",
                                 "scope":"#/properties/autoscaling/properties/target_memory_enabled"
                              },
                              {
                                 "rule": {
                                   "effect": "SHOW",
                                   "condition": {
                                     "scope": "#/properties/autoscaling/properties/target_memory_enabled",
                                     "schema": {
                                       "const": true
                                     }
                                   }
                                 },
                                 "type": "Control",
                                 "scope": "#/properties/autoscaling/properties/target_memory_utilization"
                              }
                           ]
                        }
                     ]
                  },
                  {
                     "type":"Category",
                     "label":"Exposed Ports",
                     "elements":[
                        {
                           "type":"Control",
                           "label":"Main HTTP Port",
                           "scope":"#/properties/main_http_port"
                        },
                        {
                           "type":"Control",
                           "scope":"#/properties/additional_ports",
                           "options":{
                              "detail":{
                                 "type":"VerticalLayout",
                                 "elements":[
                                    {
                                       "type":"Control",
                                       "scope":"#/properties/port"
                                    },
                                    {
                                       "type":"Control",
                                       "scope":"#/properties/type"
                                    }
                                 ]
                              }
                           }
                        }
                     ]
                  },
                  {
                     "type":"Category",
                     "label":"Cluster-local URL name",
                     "elements":[
                        {
                           "type":"Control",
                           "scope":"#/properties/service_to_service_name"
                        }
                     ]
                  },
                  {
                     "type":"Category",
                     "label":"Scheduled Stop",
                     "elements":[
                        {
                           "type":"Control",
                           "scope":"#/properties/scheduled_stop/properties/enabled"
                        },
                        {
                           "rule":{
                              "effect":"SHOW",
                              "condition":{
                                 "scope":"#/properties/scheduled_stop/properties/enabled",
                                 "schema":{
                                    "const":true
                                 }
                              }
                           },
                           "type":"Control",
                           "scope":"#/properties/scheduled_stop/properties/timer"
                        }
                     ]
                  },
                  {
                    "type": "Category",
                    "label": "Protocol",
                    "elements": [
                      {
                        "type": "Control",
                        "scope": "#/properties/protocol",
                        "options": {
                          "format": "radio"
                        }
                      }
                    ]
                  },
                  {
                     "type":"Category",
                     "label":"Continuous deployment",
                     "elements":[
                        {
                           "type":"Control",
                           "scope":"#/properties/continuous_delivery/properties/enabled"
                        },
                        {
                           "rule":{
                              "effect":"SHOW",
                              "condition":{
                                 "scope":"#/properties/continuous_delivery/properties/enabled",
                                 "schema":{
                                    "const":true
                                 }
                              }
                           },
                           "type":"Control",
                           "scope":"#/properties/continuous_delivery/properties/branches"
                        }
                     ]
                  },
                  {
                     "type":"Category",
                     "label":"Health Check",
                     "elements":[
                        {
                           "type":"Control",
                           "scope":"#/properties/health_check/properties/enabled"
                        },
                        {
                          "rule": {
                            "effect": "SHOW",
                            "condition": {
                              "scope": "#/properties/health_check/properties/enabled",
                              "schema": {
                                "const": true
                              }
                            }
                          },
                          "type": "Control",
                          "scope": "#/properties/health_check/properties/type",
                          "options":{
                            "format":"radio"
                          }
                        },
                        {
                          "rule": {
                            "effect": "SHOW",
                            "condition": {
                              "type": "AND",
                              "conditions": [
                                {
                                  "scope": "#/properties/health_check/properties/type",
                                  "schema": {
                                    "const": "HTTP"
                                  }
                                },
                                {
                                  "scope": "#/properties/health_check/properties/enabled",
                                  "schema": {
                                    "const": true
                                  }
                                }
                              ]
                            }
                          },
                          "type": "Control",
                          "scope": "#/properties/health_check/properties/path"
                        },
                        {
                           "rule":{
                              "effect":"SHOW",
                              "condition":{
                                 "scope":"#/properties/health_check/properties/enabled",
                                 "schema":{
                                    "const":true
                                 }
                              }
                           },
                           "type":"Control",
                           "scope":"#/properties/health_check/properties/initial_delay_seconds"
                        },
                        {
                           "rule":{
                              "effect":"SHOW",
                              "condition":{
                                 "scope":"#/properties/health_check/properties/enabled",
                                 "schema":{
                                    "const":true
                                 }
                              }
                           },
                           "type":"Control",
                           "scope":"#/properties/health_check/properties/period_seconds"
                        },
                        {
                           "rule":{
                              "effect":"SHOW",
                              "condition":{
                                 "scope":"#/properties/health_check/properties/enabled",
                                 "schema":{
                                    "const":true
                                 }
                              }
                           },
                           "type":"Control",
                           "scope":"#/properties/health_check/properties/timeout_seconds"
                        }
                     ]
                  }
               ]
            }
         ]
      },
      "properties":{
         "asset_type":{
            "type":"string",
            "export":false,
            "default":"docker-image"
         },
         "ram_memory":{
            "type":"integer",
            "oneOf":[
               {
                  "const":64,
                  "title":"64 MB"
               },
               {
                  "const":128,
                  "title":"128 MB"
               },
               {
                  "const":256,
                  "title":"256 MB"
               },
               {
                  "const":512,
                  "title":"512 MB"
               },
               {
                  "const":1024,
                  "title":"1 GB"
               },
               {
                  "const":2048,
                  "title":"2 GB"
               },
               {
                  "const":4096,
                  "title":"4 GB"
               },
               {
                  "const":8192,
                  "title":"8 GB"
               },
               {
                  "const":16384,
                  "title":"16 GB"
               }
            ],
            "title":"RAM Memory",
            "default":128,
            "description":"Amount of RAM memory to allocate to the container (in MB)"
         },
         "ram_memory_limit":{
            "type":["integer","null"],
            "oneOf":[
               {"const":null,  "title":"Same as request"},
               {"const":64,    "title":"64 MB"},
               {"const":128,   "title":"128 MB"},
               {"const":256,   "title":"256 MB"},
               {"const":512,   "title":"512 MB"},
               {"const":1024,  "title":"1 GB"},
               {"const":2048,  "title":"2 GB"},
               {"const":4096,  "title":"4 GB"},
               {"const":8192,  "title":"8 GB"},
               {"const":16384, "title":"16 GB"}
            ],
            "title":"RAM Memory Limit",
            "default":null,
            "minimum":{
               "$data":"1/ram_memory"
            },
            "description":"Maximum memory the container can use (in MB). Pick 'Same as request' to leave it equal to the request value."
         },
         "visibility":{
            "type":"string",
            "oneOf":[
               {
                  "const":"public",
                  "title":{{ $publicLabel | data.ToJSON }},
                  "description":"Public, reachable by anyone"
               },
               {
                  "const":"internal",
                  "title":{{ $internalLabel | data.ToJSON }},
                  "description":"Only visible inside your organization"
               }
            ],
            "title":"Visibility",
            "default":"{{ $visibility }}",
            "editableOn": [
                "create"
            ],
            "description":"Define whether the scope is publicly accessible or private to your account"
         },
         "autoscaling":{
            "type":"object",
            "properties":{
               "max_replicas":{
                  "type":"integer",
                  "title":"Maximum Replicas",
                  "default":5,
                  "maximum":20,
                  "minimum":1,
                  "description":"Maximum number of instances to scale to"
               },
               "min_replicas":{
                  "type":"integer",
                  "title":"Minimum Replicas",
                  "default":1,
                  "maximum":10,
                  "minimum":1,
                  "description":"Minimum number of instances to maintain"
               },
               "target_cpu_utilization":{
                  "type":"integer",
                  "title":"Target CPU Utilization (%)",
                  "default":70,
                  "maximum":90,
                  "minimum":50,
                  "description":"CPU utilization threshold that triggers scaling"
               },
               "target_memory_enabled": {
                 "type": "boolean",
                 "title": "Scale by memory",
                 "default": false
               },
               "target_memory_utilization": {
                 "type": "integer",
                 "title": "Target memory utilization (%)",
                 "default": 70,
                 "maximum": 90,
                 "minimum": 50,
                 "description": "Memory utilization threshold that triggers scaling"
               }
            }
         },
         "health_check":{
            "type":"object",
            "properties":{
               "path":{
                  "type":"string",
                  "title":"Health Check Path",
                  "default":"/health",
                  "description":"HTTP path for health check requests"
               },
               "enabled":{
                  "type":"boolean",
                  "title":"Enable Health Check",
                  "default":true
               },
               "period_seconds":{
                  "type":"integer",
                  "title":"Check Interval",
                  "default":10,
                  "maximum":300,
                  "minimum":1,
                  "description":"Seconds between health checks",
                  "exclusiveMinimum": {
                     "$data": "1/timeout_seconds"
                  }
               },
               "timeout_seconds":{
                  "type":"integer",
                  "title":"Timeout",
                  "default":5,
                  "maximum":60,
                  "minimum":1,
                  "description":"Seconds to wait for a health check response"
               },
               "initial_delay_seconds":{
                  "type":"integer",
                  "title":"Initial Delay",
                  "default":30,
                  "maximum":300,
                  "minimum":0,
                  "description":"Seconds to wait before starting health checks"
               },
               "type": {
                 "type": "string",
                 "title": "Health check type",
                 "default": "HTTP",
                 "enum": [
                   "HTTP",
                   "TCP"
                 ],
                 "description": "To be applied in startup, readiness and liveness probes"
               }
            }
         },
         "scaling_type":{
            "enum":[
               "fixed",
               "auto"
            ],
            "type":"string",
            "title":"Scaling Type",
            "default":"fixed",
            "description":"Choose between fixed number of instances or automatic scaling"
         },
         "cpu_millicores":{
            "type":"integer",
            "title":"CPU Millicores",
            "default":100,
            "maximum":4000,
            "minimum":100,
            "description":"Amount of CPU to allocate (in millicores, 1000m = 1 CPU core)"
         },
         "cpu_millicores_limit":{
            "type":["integer","null"],
            "oneOf":[
               {"const":null, "title":"Same as request"},
               {"const":100,  "title":"100 m"},
               {"const":250,  "title":"250 m"},
               {"const":500,  "title":"500 m"},
               {"const":1000, "title":"1000 m"},
               {"const":2000, "title":"2000 m"},
               {"const":4000, "title":"4000 m"}
            ],
            "title":"CPU Millicores Limit",
            "default":null,
            "minimum":{
               "$data":"1/cpu_millicores"
            },
            "description":"Maximum CPU the container can use (in millicores). Pick 'Same as request' to leave it equal to the request value."
         },
         "scheduled_stop":{
            "type":"object",
            "title":"Scheduled Stop",
            "required":[
               "enabled",
               "timer"
            ],
            "properties":{
               "timer":{
                  "type":"string",
                  "oneOf":[
                     {
                        "const":"3600",
                        "title":"1 hour"
                     },
                     {
                        "const":"10800",
                        "title":"3 hours"
                     },
                     {
                        "const":"21600",
                        "title":"6 hours"
                     },
                     {
                        "const":"43200",
                        "title":"12 hours"
                     },
                     {
                        "const":"tonight",
                        "title":"Tonight"
                     }
                  ],
                  "title":"Stop After",
                  "default":"3600",
                  "description":"When to automatically stop the service"
               },
               "enabled":{
                  "type":"boolean",
                  "title":"Enable Scheduled Stop",
                  "default":false,
                  "description":"Automatically stop the service after a specified time"
               }
            },
            "description":"Configure automatic stopping of the service"
         },
         "fixed_instances":{
            "type":"integer",
            "title":"Number of Instances",
            "default":1,
            "maximum":10,
            "minimum":1,
            "description":"Fixed number of instances to run"
         },
         "main_http_port":{
            "type":"integer",
            "title":"Main HTTP Port",
            "default":8080,
            "minimum":1024,
            "maximum":65535,
            "description":"Port where your application's main HTTP listener binds. Default 8080."
         },
         "additional_ports":{
            "type":"array",
            "items":{
               "type":"object",
               "required":[
                  "port",
                  "type"
               ],
               "properties":{
                  "port":{
                     "type":"integer",
                     "title":"Port Number",
                     "maximum":55535,
                     "minimum":1024,
                     "description":"The port number your application binds and the scope exposes (1024-55535). Its traffic-manager sidecar takes this port plus 10000."
                  },
                  "type":{
                     "enum":[
                        "GRPC",
                        "HTTP"
                     ],
                     "type":"string",
                     "title":"Port Type",
                     "default": "HTTP",
                     "description":"The protocol type for this port"
                  }
               }
            },
            "title":"Additional Ports",
            "default":[

            ],
            "description":"Configure additional ports for your application"
         },
         "service_to_service_name":{
            "type":"string",
            "title":"Cluster-local URL name",
            "default":"",
            "pattern":"^([a-z]([-a-z0-9]*[a-z0-9])?)?$",
            "maxLength":63,
            "description":"Only the name, without dots: the URL is {name}.{namespace}.svc.cluster.local. Empty: {app}-{scope}. Changing it is on you: clients of the old URL stop resolving, and the deploy fails if a Service with this name already exists in the namespace."
         },
         "continuous_delivery":{
            "type":"object",
            "title":"Continuous Delivery",
            "required":[
               "enabled",
               "branches"
            ],
            "properties":{
               "enabled":{
                  "type":"boolean",
                  "title":"Enable Continuous Delivery",
                  "default":false,
                  "description":"Automatically deploy new versions from specified branches"
               },
               "branches":{
                  "type":"array",
                  "items":{
                     "type":"string"
                  },
                  "title":"Branches",
                  "default":[
                     "main"
                  ],
                  "description":"Git branches to monitor for automatic deployment"
               }
            },
            "description":"Configure automatic deployment from Git branches"
         },
         "custom_domains": {
            "type": "object",
            "required": [
               "enabled"
            ],
            "properties": {
               "enabled": {
               "type": "boolean",
               "default": true
               }
            }
         },
         "protocol": {
           "type": "string",
           "oneOf": [
             {
               "const": "http",
               "title": "HTTP connections",
               "description": "Enable http web server"
             },
             {
               "const": "web_sockets",
               "title": "Web sockets",
               "description": "Enable web sockets connections"
             }
           ],
           "title": "Protocol",
           "default": "http",
           "description": "Define the inbound traffic the application will accept"
         }
      }
   }
  },
  "name": "Containers",
  "selectors": {
    "category": "Scope",
    "imported": false,
    "provider": "Agent",
    "sub_category": "Containers"
  },
  "type": "scope",
  "use_default_actions": false,
  "visible_to": [
    "{{ env.Getenv "NRN" }}"
  ]
}
