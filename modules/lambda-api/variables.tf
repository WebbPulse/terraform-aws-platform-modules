variable "function_name" {
  description = "Name of the API function, as-is, for example carmodpicker-production-api. It also names the default log group, the warm ping rule and the version pruner. Changing it replaces the function."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{1,64}$", var.function_name))
    error_message = "function_name must be 1 to 64 characters of letters, digits, hyphens and underscores."
  }
}

variable "role_arn" {
  description = "ARN of the execution role the function runs as. The application owns the role; this module only attaches policy_arns to it. The worker uses the same role unless worker.role_arn names another."
  type        = string

  validation {
    condition     = can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:role/.+$", var.role_arn))
    error_message = "role_arn must be an IAM role ARN of the form arn:aws:iam::<account>:role/<path/><name>."
  }
}

variable "policy_arns" {
  description = "Managed policy ARNs to attach to role_arn, keyed by a stable name such as dynamodb or secrets. The key is the Terraform address of the attachment, so it must be known at plan time; the ARN may be unknown. The functions are created after every attachment, so a VPC function's network grant exists before CreateFunction checks it."
  type        = map(string)
  default     = {}

  validation {
    condition     = alltrue([for k, arn in var.policy_arns : can(regex("^arn:aws[a-z-]*:iam::([0-9]{12}|aws):policy/.+$", arn))])
    error_message = "Every policy_arns value must be a managed policy ARN of the form arn:aws:iam::<account or aws>:policy/<name>."
  }
}

variable "artifact" {
  description = <<-EOT
    The deployment zip in S3, shared by the API function and the worker. The fields are the
    outputs of the WebbPulse-Artifacts python-lambda-zip workflow, passed through unchanged:
      s3_bucket          s3-bucket, the environment's LAMBDA_ARTIFACT_BUCKET
      s3_key             s3-key, lambda/<artifact-name>/<content-hash>.zip
      s3_object_version  s3-object-version, empty on an unversioned bucket
      source_code_hash   source-code-hash, the base64 SHA-256 of the stored zip
    An empty s3_object_version or source_code_hash is treated as unset. Terraform owns the code: a
    new key, version id or hash updates the code, publishes a version and moves the alias in the
    same apply.
  EOT

  type = object({
    s3_bucket         = string
    s3_key            = string
    s3_object_version = optional(string)
    source_code_hash  = optional(string)
  })

  validation {
    condition     = length(var.artifact.s3_bucket) > 0 && length(var.artifact.s3_key) > 0
    error_message = "artifact.s3_bucket and artifact.s3_key must both be non-empty."
  }

  validation {
    condition     = try(var.artifact.source_code_hash, null) == null || can(regex("^([A-Za-z0-9+/]{43}=)?$", var.artifact.source_code_hash))
    error_message = "artifact.source_code_hash must be the base64 SHA-256 of the zip, 44 characters ending in =, the workflow's source-code-hash output."
  }
}

variable "handler" {
  description = "API function handler. With the Web Adapter on, the startup script at the package root that execs the web server; without it, a Python module.attribute."
  type        = string
  default     = "run.sh"

  validation {
    condition     = length(var.handler) > 0
    error_message = "handler must not be empty."
  }
}

variable "web_adapter_layer_arn" {
  description = "Lambda Web Adapter layer attached to the API function, pinned to 1.0.1 for arm64 in us-west-2. Its region and architecture must match the function's. Null turns the adapter off: no layer and no exec wrapper, for a plain Python handler."
  type        = string
  default     = "arn:aws:lambda:us-west-2:753240598075:layer:LambdaAdapterLayerArm64:28"

  validation {
    condition     = var.web_adapter_layer_arn == null || can(regex("^arn:aws[a-z-]*:lambda:[a-z0-9-]+:[0-9]{12}:layer:[A-Za-z0-9_-]+:[0-9]+$", var.web_adapter_layer_arn))
    error_message = "web_adapter_layer_arn must be a versioned layer ARN, arn:aws:lambda:<region>:<account>:layer:<name>:<version>."
  }
}

variable "web_adapter_port" {
  description = "Port the application listens on, set as AWS_LWA_PORT. The startup script must bind it."
  type        = number
  default     = 8080

  validation {
    condition     = var.web_adapter_port >= 1024 && var.web_adapter_port <= 65535 && !contains([9001, 3000], var.web_adapter_port)
    error_message = "web_adapter_port must be 1024 to 65535, and not 9001 (Lambda Runtime API) or 3000 (Lambda Extensions API)."
  }
}

variable "web_adapter_readiness_check_path" {
  description = "Path the Web Adapter polls during init until the application answers, set as AWS_LWA_READINESS_CHECK_PATH."
  type        = string
  default     = "/health"

  validation {
    condition     = startswith(var.web_adapter_readiness_check_path, "/")
    error_message = "web_adapter_readiness_check_path must start with /."
  }
}

variable "runtime" {
  description = "Lambda managed runtime identifier. SnapStart needs python3.12 or later."
  type        = string
  default     = "python3.13"
}

variable "architectures" {
  description = "Instruction set the functions run on, exactly one of [\"arm64\"] or [\"x86_64\"]. The package must be built for it."
  type        = list(string)
  default     = ["arm64"]

  validation {
    condition     = length(var.architectures) == 1 && contains(["x86_64", "arm64"], var.architectures[0])
    error_message = "architectures must be exactly one of [\"arm64\"] or [\"x86_64\"]."
  }
}

variable "memory_size" {
  description = "Memory of the API function in MB, which also sets its CPU share. Lambda accepts 128 to 10240."
  type        = number
  default     = 1024

  validation {
    condition     = var.memory_size >= 128 && var.memory_size <= 10240
    error_message = "memory_size must be between 128 and 10240 MB."
  }
}

variable "timeout" {
  description = "Maximum run time of the API function in seconds. 29 is the HTTP API integration's own ceiling, so a longer timeout only lets the function run on after the client has its 503."
  type        = number
  default     = 29

  validation {
    condition     = var.timeout >= 1 && var.timeout <= 900
    error_message = "timeout must be between 1 and 900 seconds."
  }
}

variable "description" {
  description = "Description shown on the API function. Null for none."
  type        = string
  default     = null
}

variable "environment_variables" {
  description = "Environment variables of the API function, and the base the worker's own environment_variables merge over. An empty map leaves the environment block out."
  type        = map(string)
  default     = {}
}

variable "layers" {
  description = "Further layer ARNs attached after the Web Adapter layer, in order. Lambda allows 5 in all, so 4 while the adapter is on."
  type        = list(string)
  default     = []

  validation {
    condition     = length(var.layers) <= (var.web_adapter_layer_arn == null ? 5 : 4)
    error_message = "Lambda accepts at most 5 layers on a function, and the Web Adapter layer is one of them while web_adapter_layer_arn is set."
  }
}

variable "reserved_concurrent_executions" {
  description = "Reserved concurrency of the API function. Null, or -1, for no reservation."
  type        = number
  default     = null

  validation {
    condition     = var.reserved_concurrent_executions == null || var.reserved_concurrent_executions >= -1
    error_message = "reserved_concurrent_executions must be -1 or greater, or null for no reservation."
  }
}

variable "tracing_mode" {
  description = "X-Ray tracing mode, Active or PassThrough, for both functions. Null, the default, leaves the block out, which the service reads as PassThrough. Active needs xray:PutTraceSegments and xray:PutTelemetryRecords on the role, which this module does not grant because it does not own the role."
  type        = string
  default     = null

  validation {
    condition     = var.tracing_mode == null || contains(["Active", "PassThrough"], coalesce(var.tracing_mode, "Active"))
    error_message = "tracing_mode must be Active, PassThrough, or null."
  }
}

variable "log_retention_days" {
  description = "Retention in days of every log group this module creates: the API function's, the worker's and the pruner's. 0 means never expire."
  type        = number
  default     = 14

  validation {
    condition = contains([
      0, 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096,
      1827, 2192, 2557, 2922, 3288, 3653,
    ], var.log_retention_days)
    error_message = "log_retention_days must be one of the values CloudWatch Logs accepts: 0, 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365, 400, 545, 731, 1096, 1827, 2192, 2557, 2922, 3288, 3653."
  }
}

variable "log_format" {
  description = "Format Lambda writes its platform logs in for both functions, JSON or Text."
  type        = string
  default     = "JSON"

  validation {
    condition     = contains(["JSON", "Text"], var.log_format)
    error_message = "log_format must be JSON or Text."
  }
}

variable "application_log_level" {
  description = "Minimum application log level Lambda forwards for both functions. Only meaningful with log_format JSON."
  type        = string
  default     = null

  validation {
    condition     = var.application_log_level == null || contains(["TRACE", "DEBUG", "INFO", "WARN", "ERROR", "FATAL"], coalesce(var.application_log_level, "INFO"))
    error_message = "application_log_level must be one of TRACE, DEBUG, INFO, WARN, ERROR, FATAL, or null."
  }
}

variable "system_log_level" {
  description = "Minimum platform log level Lambda forwards for both functions. Only meaningful with log_format JSON."
  type        = string
  default     = null

  validation {
    condition     = var.system_log_level == null || contains(["DEBUG", "INFO", "WARN"], coalesce(var.system_log_level, "INFO"))
    error_message = "system_log_level must be one of DEBUG, INFO, WARN, or null."
  }
}

variable "vpc_config" {
  description = "Run both functions in a VPC. Null, the default, leaves them outside one. The role then needs the ENI permissions of AWSLambdaVPCAccessExecutionRole, which can be passed in policy_arns."
  type = object({
    subnet_ids         = list(string)
    security_group_ids = list(string)
  })
  default = null

  validation {
    condition     = var.vpc_config == null || length(coalesce(try(var.vpc_config.subnet_ids, null), [])) > 0
    error_message = "vpc_config.subnet_ids must list at least one subnet."
  }

  validation {
    condition     = var.vpc_config == null || length(coalesce(try(var.vpc_config.security_group_ids, null), [])) > 0
    error_message = "vpc_config.security_group_ids must list at least one security group."
  }
}

variable "alias_name" {
  description = "Name of the alias every published version is promoted to, on the API function and the worker alike. The HTTP API integration and the warm ping invoke it, never the unqualified function."
  type        = string
  default     = "live"

  validation {
    condition     = can(regex("^[a-zA-Z0-9_-]{1,128}$", var.alias_name)) && !can(regex("^[0-9]+$", var.alias_name))
    error_message = "alias_name must be 1 to 128 letters, digits, hyphens and underscores, and not all digits, which Lambda reserves for version numbers."
  }
}

variable "snapstart" {
  description = "Turn on SnapStart for the API function's published versions. Every published version is then snapshotted and its cache billed while the version exists, which is what the version pruner keeps to one."
  type        = bool
  default     = false
}

variable "warm_ping" {
  description = "Invoke the API alias on warm_ping_schedule_expression with a synthetic HTTP API request for warm_ping_path, so one execution environment stays initialised. The application answers the path cheaply; it is never routed through API Gateway, so it is not reachable from outside."
  type        = bool
  default     = true
}

variable "warm_ping_schedule_expression" {
  description = "EventBridge schedule of the warm ping."
  type        = string
  default     = "rate(5 minutes)"

  validation {
    condition     = can(regex("^(rate|cron)\\(.+\\)$", var.warm_ping_schedule_expression))
    error_message = "warm_ping_schedule_expression must be a rate(...) or cron(...) expression."
  }
}

variable "warm_ping_path" {
  description = "Path of the synthetic GET request the warm ping sends, answered by the application without touching a dependency. /health is what the existing applications already serve."
  type        = string
  default     = "/health"

  validation {
    condition     = startswith(var.warm_ping_path, "/")
    error_message = "warm_ping_path must start with a slash."
  }
}

variable "warm_ping_payload" {
  description = "Full JSON event the warm ping sends, replacing the generated HTTP API 2.0 request for warm_ping_path. Null, the default, keeps the generated one; set it when the handler is not an HTTP API 2.0 adapter."
  type        = string
  default     = null

  validation {
    condition     = var.warm_ping_payload == null || can(jsondecode(coalesce(var.warm_ping_payload, "{}")))
    error_message = "warm_ping_payload must be a JSON string, for example jsonencode({ warm = true })."
  }
}

variable "prune_versions" {
  description = "Create the version pruner: a small function that deletes every published version of the API function and the worker older than the version their aliases point at. It runs once per apply that moves an alias and again on prune_schedule_expression."
  type        = bool
  default     = true
}

variable "prune_schedule_expression" {
  description = "EventBridge schedule the version pruner also runs on, catching a version published outside Terraform or an apply whose prune call failed."
  type        = string
  default     = "rate(1 day)"

  validation {
    condition     = can(regex("^(rate|cron)\\(.+\\)$", var.prune_schedule_expression))
    error_message = "prune_schedule_expression must be a rate(...) or cron(...) expression."
  }
}

variable "pruner_function_name" {
  description = "Name of the version pruner function and its role. Null for <function_name>-prune, which needs a function_name of 58 characters or fewer."
  type        = string
  default     = null

  validation {
    condition     = var.pruner_function_name == null || can(regex("^[A-Za-z0-9_-]{1,64}$", coalesce(var.pruner_function_name, "x")))
    error_message = "pruner_function_name must be 1 to 64 characters of letters, digits, hyphens and underscores."
  }

  validation {
    condition     = var.pruner_function_name != null || !var.prune_versions || length(var.function_name) <= 58
    error_message = "The pruner's default name, <function_name>-prune, would pass the 64 characters Lambda and IAM accept. Set pruner_function_name."
  }
}

variable "worker" {
  description = <<-EOT
    An optional second function built from the same artifact with a different handler, for queue or
    stream consumers and scheduled jobs. Null, the default, creates none. It publishes and gets an
    alias like the API function, so both move to the same build in one apply, and the pruner keeps it
    to one version too. The application wires its triggers to the worker_alias_arn output.

    Per field:
      function_name                  required, the worker's name as-is
      handler                        required, its entry point in the shared package
      web_adapter                    run it behind the Web Adapter like the API function, false
                                     when unset: true for a FastAPI consumer whose startup script
                                     serves AWS_LWA_PASS_THROUGH_PATH, false for a Python handler
      memory_size                    MB, 1024 when unset
      timeout                        seconds, 1 to 900, 60 when unset
      environment_variables          merged over the top-level environment_variables
      role_arn                       another execution role; the top-level role_arn when unset
      reserved_concurrent_executions null or -1 for no reservation
      snapstart                      SnapStart on its published versions, false when unset
      description                    shown on the function
  EOT

  type = object({
    function_name                  = string
    handler                        = string
    web_adapter                    = optional(bool, false)
    memory_size                    = optional(number, 1024)
    timeout                        = optional(number, 60)
    environment_variables          = optional(map(string), {})
    role_arn                       = optional(string)
    reserved_concurrent_executions = optional(number)
    snapstart                      = optional(bool, false)
    description                    = optional(string)
  })
  default = null

  validation {
    condition     = var.worker == null || can(regex("^[A-Za-z0-9_-]{1,64}$", try(var.worker.function_name, "")))
    error_message = "worker.function_name must be 1 to 64 characters of letters, digits, hyphens and underscores."
  }

  validation {
    condition     = var.worker == null || try(var.worker.function_name, null) != var.function_name
    error_message = "worker.function_name must differ from function_name."
  }

  validation {
    condition     = var.worker == null || length(try(var.worker.handler, "")) > 0
    error_message = "worker.handler must not be empty."
  }

  validation {
    condition     = var.worker == null || !try(var.worker.web_adapter, false) || var.web_adapter_layer_arn != null
    error_message = "worker.web_adapter needs web_adapter_layer_arn set."
  }

  validation {
    condition     = var.worker == null || (try(var.worker.memory_size, 1024) >= 128 && try(var.worker.memory_size, 1024) <= 10240)
    error_message = "worker.memory_size must be between 128 and 10240 MB."
  }

  validation {
    condition     = var.worker == null || (try(var.worker.timeout, 60) >= 1 && try(var.worker.timeout, 60) <= 900)
    error_message = "worker.timeout must be between 1 and 900 seconds."
  }

  validation {
    condition     = var.worker == null || try(var.worker.role_arn, null) == null || can(regex("^arn:aws[a-z-]*:iam::[0-9]{12}:role/.+$", try(var.worker.role_arn, "")))
    error_message = "worker.role_arn must be an IAM role ARN of the form arn:aws:iam::<account>:role/<path/><name>."
  }
}

variable "tags" {
  description = "Extra tags on every resource this module creates, on top of the provider's default_tags."
  type        = map(string)
  default     = {}
}
