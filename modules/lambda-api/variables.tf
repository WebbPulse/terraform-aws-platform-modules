variable "name" {
  description = "Prefix of every name this module derives: the API function <name>-api, a worker <name>-<key>, the roles <name>-api, <name>-worker and <name>-worker-<key> for a worker with its own role, the pruner <name>-prune, the settings publisher <name>-settings and the warm ping rule <name>-warm-ping. For example carmodpicker-production."
  type        = string

  validation {
    condition     = can(regex("^[A-Za-z0-9_-]{1,54}$", var.name))
    error_message = "name must be 1 to 54 characters of letters, digits, hyphens and underscores, so every derived name stays within the 64 characters Lambda, IAM and EventBridge accept."
  }
}

variable "function_name" {
  description = "Name of the API function, as-is. Null for <name>-api. Set it to adopt an existing function under its current name; changing it replaces the function."
  type        = string
  default     = null

  validation {
    condition     = var.function_name == null || can(regex("^[A-Za-z0-9_-]{1,64}$", coalesce(var.function_name, "x")))
    error_message = "function_name must be 1 to 64 characters of letters, digits, hyphens and underscores."
  }
}

variable "code_delivery" {
  description = <<-EOT
    Who moves the code after the function exists.
      ci         the default. Terraform creates the functions from artifact without publishing,
                 points each alias at $LATEST, and from then on ignores the code and the aliases'
                 function_version. The deploy job is the only publisher: update-function-code
                 --publish takes the code and the current configuration into a new version, and
                 update-alias moves every alias in deploy_targets, with the deploy_policy_json
                 grants. A Terraform change to configuration lands on $LATEST only and goes live
                 at the next deploy.
      terraform  artifact is the code of record: a new key, version or hash updates the code,
                 publishes a version and moves every alias in the same apply.
    Switching changes the resource addresses, ci_managed to terraform_managed; move them with
    terraform state mv rather than letting Terraform replace the functions.
  EOT
  type        = string
  default     = "ci"

  validation {
    condition     = contains(["ci", "terraform"], var.code_delivery)
    error_message = "code_delivery must be ci or terraform."
  }
}

variable "artifact" {
  description = <<-EOT
    The deployment zip in S3, shared by the API function and every worker. The fields are the
    outputs of the WebbPulse-Artifacts python-lambda-zip workflow, passed through unchanged:
      s3_bucket          s3-bucket, the environment's LAMBDA_ARTIFACT_BUCKET
      s3_key             s3-key, lambda/<artifact-name>/<content-hash>.zip
      s3_object_version  s3-object-version, empty on an unversioned bucket
      source_code_hash   source-code-hash, the base64 SHA-256 of the stored zip
    An empty s3_object_version or source_code_hash is treated as unset. With code_delivery ci the
    object is read only when bootstrap_package is artifact, as the package the functions are
    created from; changing it later is ignored and replaces nothing. With the default placeholder
    the key need not exist yet. Either way its key's directory is the prefix deploy_policy_json
    lets the deploy job read.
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

variable "deploy_artifact_s3_prefix" {
  description = "Key prefix deploy_policy_json grants s3:GetObject under. Null for the directory of artifact.s3_key, lambda/<artifact-name> for the workflow's keys."
  type        = string
  default     = null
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

variable "ephemeral_storage_size" {
  description = "Size of the API function's /tmp in MB, 512 to 10240."
  type        = number
  default     = 512

  validation {
    condition     = var.ephemeral_storage_size >= 512 && var.ephemeral_storage_size <= 10240
    error_message = "ephemeral_storage_size must be between 512 and 10240 MB."
  }
}

variable "environment_variables" {
  description = "Environment variables of the API function, and the base every worker's own environment_variables merge over. Each function's merged environment, adapter variables included, must stay under Lambda's 4 KB, measured as JSON; the plan fails with the size when it does not."
  type        = map(string)
  default     = {}
}

variable "reserved_concurrent_executions" {
  description = "Reserved concurrency of the API function. Null, the default, reserves none."
  type        = number
  default     = null

  validation {
    condition     = var.reserved_concurrent_executions == null || var.reserved_concurrent_executions >= -1
    error_message = "reserved_concurrent_executions must be -1 or greater, or null for no reservation."
  }
}

variable "snapstart" {
  description = "Turn on SnapStart for the API function's published versions. Every published version is then snapshotted and its cache billed while the version exists, which the version pruner bounds."
  type        = bool
  default     = false
}

variable "lambda_permission_statement_id" {
  description = "Statement id the http-api module gives the alias's invoke permission, carried in the http_api_integration output. Null lets http-api derive one. Pin a value distinct from the old permission's when moving an existing function onto this module, so the new grant is created alongside the old one instead of colliding with it."
  type        = string
  default     = null

  validation {
    condition     = var.lambda_permission_statement_id == null || can(regex("^[A-Za-z0-9_-]{1,100}$", coalesce(var.lambda_permission_statement_id, "x")))
    error_message = "lambda_permission_statement_id must be 1 to 100 letters, digits, hyphens and underscores."
  }
}

variable "workers" {
  description = <<-EOT
    Further functions built from the same artifact with their own handler, for queue or stream
    consumers and scheduled jobs, keyed by a short name. Each publishes and gets the alias_name
    alias like the API function, runs as the shared worker role unless it sets its own role, and
    is pruned the same way. The
    application owns their triggers: wire an event source mapping to the workers output's
    alias_arn. Cap an SQS consumer's concurrency on its mapping with scaling_config
    maximum_concurrency. That setting is SQS-only, so cap a Kinesis or DynamoDB stream consumer
    with reserved_concurrent_executions instead.

    Per field:
      function_name                  the worker's name as-is; <name>-<key> when unset
      handler                        required, its entry point in the shared package
      web_adapter                    run it behind the Web Adapter, false when unset: true for a
                                     FastAPI consumer whose startup script serves
                                     AWS_LWA_PASS_THROUGH_PATH, false for a Python handler
      memory_size                    MB, 1024 when unset
      timeout                        seconds, 1 to 900, 60 when unset
      ephemeral_storage_size         /tmp in MB, 512 to 10240, 512 when unset
      environment_variables          merged over the top-level environment_variables
      inherit_api_environment        true by default, merging the top-level environment_variables
                                     under the worker's own; false gives the worker only its own
                                     environment_variables plus what the module injects, which is
                                     AWS_LAMBDA_EXEC_WRAPPER, AWS_LWA_PORT and
                                     AWS_LWA_READINESS_CHECK_PATH when web_adapter is true
      reserved_concurrent_executions unset by default; opt in to cap a stream consumer
      snapstart                      SnapStart on its published versions, false when unset
      description                    shown on the function
      extra_aliases                  further aliases kept on the same version as alias_name, one
                                     per stream consumer that needs its own qualifier
      sqs_visibility_timeout_seconds superseded by the lambda-event-source module's per-mapping
                                     check, which covers a worker fed by several queues; still
                                     checked to be at least six times timeout when set
      role                           run this worker as its own execution role instead of the shared
                                     one. Same fields as worker_role, none inherited from it; its
                                     name defaults to <name>-worker-<key>. {} gives a role with only
                                     the logs, tracing and VPC grants. Unset keeps the shared role
  EOT

  type = map(object({
    function_name                  = optional(string)
    handler                        = string
    web_adapter                    = optional(bool, false)
    memory_size                    = optional(number, 1024)
    timeout                        = optional(number, 60)
    ephemeral_storage_size         = optional(number, 512)
    environment_variables          = optional(map(string), {})
    inherit_api_environment        = optional(bool, true)
    reserved_concurrent_executions = optional(number)
    snapstart                      = optional(bool, false)
    description                    = optional(string)
    extra_aliases                  = optional(list(string), [])
    sqs_visibility_timeout_seconds = optional(number)
    role = optional(object({
      name                   = optional(string)
      additional_policy_arns = optional(map(string), {})
      inline_policies        = optional(map(string), {})
      secret_arns            = optional(list(string), [])
      kms_key_arns           = optional(list(string), [])
      kms_via_services       = optional(list(string))
      permissions_boundary   = optional(string)
      dynamodb_access = optional(object({
        read_write = optional(list(string), [])
        read_only  = optional(list(string), [])
        streams    = optional(list(string), [])
      }), {})
    }))
  }))
  default = {}

  validation {
    condition     = alltrue([for k, _ in var.workers : can(regex("^[a-z0-9][a-z0-9-]{0,30}$", k)) && k != "api"])
    error_message = "workers keys must be 1 to 31 lowercase letters, digits and hyphens, and not api, which names the API function."
  }

  validation {
    condition     = alltrue([for _, w in var.workers : w.function_name == null || can(regex("^[A-Za-z0-9_-]{1,64}$", coalesce(w.function_name, "x")))])
    error_message = "A worker's function_name must be 1 to 64 characters of letters, digits, hyphens and underscores."
  }

  validation {
    condition     = alltrue([for _, w in var.workers : length(w.handler) > 0])
    error_message = "A worker's handler must not be empty."
  }

  validation {
    condition     = alltrue([for _, w in var.workers : !w.web_adapter || var.web_adapter_layer_arn != null])
    error_message = "A worker with web_adapter needs web_adapter_layer_arn set."
  }

  validation {
    condition     = alltrue([for _, w in var.workers : w.memory_size >= 128 && w.memory_size <= 10240])
    error_message = "A worker's memory_size must be between 128 and 10240 MB."
  }

  validation {
    condition     = alltrue([for _, w in var.workers : w.timeout >= 1 && w.timeout <= 900])
    error_message = "A worker's timeout must be between 1 and 900 seconds."
  }

  validation {
    condition     = alltrue([for _, w in var.workers : w.ephemeral_storage_size >= 512 && w.ephemeral_storage_size <= 10240])
    error_message = "A worker's ephemeral_storage_size must be between 512 and 10240 MB."
  }

  validation {
    condition = alltrue([for _, w in var.workers : alltrue([
      for a in w.extra_aliases : can(regex("^[a-zA-Z0-9_-]{1,128}$", a)) && !can(regex("^[0-9]+$", a)) && a != var.alias_name
    ]) && length(distinct(w.extra_aliases)) == length(w.extra_aliases)])
    error_message = "A worker's extra_aliases must be distinct names of 1 to 128 letters, digits, hyphens and underscores, not all digits, and not alias_name."
  }

  validation {
    condition = alltrue([for _, w in var.workers :
      w.sqs_visibility_timeout_seconds == null || try(w.sqs_visibility_timeout_seconds >= 6 * w.timeout, false)
    ])
    error_message = "A queue's visibility timeout must be at least six times its worker's timeout, or a message comes back while the first attempt still runs: ${join(", ", [for k, w in var.workers : "${k} has ${coalesce(w.sqs_visibility_timeout_seconds, 0)}s against a ${w.timeout}s timeout, needs ${6 * w.timeout}s" if w.sqs_visibility_timeout_seconds != null && try(w.sqs_visibility_timeout_seconds < 6 * w.timeout, false)])}."
  }

  validation {
    condition = alltrue(flatten([
      for _, w in var.workers : [for _, arn in w.role.additional_policy_arns : can(regex("^arn:aws[a-z-]*:iam::([0-9]{12}|aws):policy/.+$", arn))] if w.role != null
    ]))
    error_message = "Every additional_policy_arns value of a worker's role must be a managed policy ARN, arn:aws:iam::<account or aws>:policy/<name>."
  }

  validation {
    condition = alltrue([
      for _, w in var.workers : w.role.kms_via_services == null || try(length(w.role.kms_via_services) > 0 && alltrue([for service in w.role.kms_via_services : can(regex("^[a-z0-9-]+$", service))]), false) if w.role != null
    ])
    error_message = "A worker role's kms_via_services must be null or a non-empty list of service prefixes such as secretsmanager, dynamodb or s3, without the region or amazonaws.com."
  }

  validation {
    condition = alltrue(flatten([
      for _, w in var.workers : [
        for arn in concat(w.role.dynamodb_access.read_write, w.role.dynamodb_access.read_only, w.role.dynamodb_access.streams) :
        can(regex("^arn:aws[a-z-]*:dynamodb:[a-z0-9-]+:[0-9]{12}:table/[A-Za-z0-9_.-]{3,255}$", arn))
      ] if w.role != null
    ]))
    error_message = "Every dynamodb_access entry of a worker's role must be a table ARN of the form arn:aws:dynamodb:<region>:<account>:table/<name>. Pass the table itself, not an index or stream ARN: the module adds /index/* and /stream/* for you."
  }

  validation {
    condition = length(distinct([for k, w in var.workers : coalesce(w.role.name, "${var.name}-worker-${k}") if w.role != null])) == length([for _, w in var.workers : w if w.role != null]) && alltrue([
      for k, w in var.workers : !contains([coalesce(var.api_role.name, "${var.name}-api"), coalesce(var.worker_role.name, "${var.name}-worker")], coalesce(w.role.name, "${var.name}-worker-${k}")) if w.role != null
    ])
    error_message = "Each worker's role needs a name of its own, different from every other worker's role and from the api and shared worker roles. To share a role between workers, leave role unset and use worker_role."
  }
}

variable "api_role" {
  description = <<-EOT
    The API function's execution role, which this module creates; it may carry several domains'
    permissions at once.
      name                    role name; <name>-api when unset
      additional_policy_arns  customer or AWS managed policy ARNs to attach, keyed by a stable
                              name known at plan time; the way past the 10,240-character limit of
                              inline policies
      inline_policies         inline policy JSON documents, keyed by a stable policy name
      secret_arns             Secrets Manager secrets the function may read with GetSecretValue
      kms_key_arns            KMS keys the function may Decrypt with, for those secrets or its data
      kms_via_services        service prefixes such as secretsmanager or dynamodb; when set, the
                              Decrypt grant carries a kms:ViaService condition naming each one in
                              the current region, so the keys decrypt only through those services.
                              Null, the default, leaves the grant unconditioned
      permissions_boundary    ARN of a permissions boundary for the role
      dynamodb_access         DynamoDB table ARNs in three tiers, read_write, read_only and
                              streams, rendered into a customer-managed policy
                              <role name>-dynamodb-access attached to the role. The module adds
                              /index/* and /stream/* itself, grants a table in both read_write and
                              read_only as read_write, and collapses duplicates, so the union of
                              every domain the role serves can be passed as is. All empty, the
                              default, creates no policy
  EOT
  type = object({
    name                   = optional(string)
    additional_policy_arns = optional(map(string), {})
    inline_policies        = optional(map(string), {})
    secret_arns            = optional(list(string), [])
    kms_key_arns           = optional(list(string), [])
    kms_via_services       = optional(list(string))
    permissions_boundary   = optional(string)
    dynamodb_access = optional(object({
      read_write = optional(list(string), [])
      read_only  = optional(list(string), [])
      streams    = optional(list(string), [])
    }), {})
  })
  default = {}

  validation {
    condition     = alltrue([for _, arn in var.api_role.additional_policy_arns : can(regex("^arn:aws[a-z-]*:iam::([0-9]{12}|aws):policy/.+$", arn))])
    error_message = "Every api_role.additional_policy_arns value must be a managed policy ARN, arn:aws:iam::<account or aws>:policy/<name>."
  }

  validation {
    condition     = var.api_role.kms_via_services == null || try(length(var.api_role.kms_via_services) > 0 && alltrue([for service in var.api_role.kms_via_services : can(regex("^[a-z0-9-]+$", service))]), false)
    error_message = "api_role.kms_via_services must be null or a non-empty list of service prefixes such as secretsmanager, dynamodb or s3, without the region or amazonaws.com."
  }

  validation {
    condition = alltrue([
      for arn in concat(var.api_role.dynamodb_access.read_write, var.api_role.dynamodb_access.read_only, var.api_role.dynamodb_access.streams) :
      can(regex("^arn:aws[a-z-]*:dynamodb:[a-z0-9-]+:[0-9]{12}:table/[A-Za-z0-9_.-]{3,255}$", arn))
    ])
    error_message = "Every api_role.dynamodb_access entry must be a table ARN of the form arn:aws:dynamodb:<region>:<account>:table/<name>. Pass the table itself, not an index or stream ARN: the module adds /index/* and /stream/* for you."
  }
}

variable "worker_role" {
  description = "The role shared by every worker that sets no role of its own, created when workers is not empty. Same fields as api_role, dynamodb_access included; its name defaults to <name>-worker."
  type = object({
    name                   = optional(string)
    additional_policy_arns = optional(map(string), {})
    inline_policies        = optional(map(string), {})
    secret_arns            = optional(list(string), [])
    kms_key_arns           = optional(list(string), [])
    kms_via_services       = optional(list(string))
    permissions_boundary   = optional(string)
    dynamodb_access = optional(object({
      read_write = optional(list(string), [])
      read_only  = optional(list(string), [])
      streams    = optional(list(string), [])
    }), {})
  })
  default = {}

  validation {
    condition     = alltrue([for _, arn in var.worker_role.additional_policy_arns : can(regex("^arn:aws[a-z-]*:iam::([0-9]{12}|aws):policy/.+$", arn))])
    error_message = "Every worker_role.additional_policy_arns value must be a managed policy ARN, arn:aws:iam::<account or aws>:policy/<name>."
  }

  validation {
    condition     = var.worker_role.kms_via_services == null || try(length(var.worker_role.kms_via_services) > 0 && alltrue([for service in var.worker_role.kms_via_services : can(regex("^[a-z0-9-]+$", service))]), false)
    error_message = "worker_role.kms_via_services must be null or a non-empty list of service prefixes such as secretsmanager, dynamodb or s3, without the region or amazonaws.com."
  }

  validation {
    condition = alltrue([
      for arn in concat(var.worker_role.dynamodb_access.read_write, var.worker_role.dynamodb_access.read_only, var.worker_role.dynamodb_access.streams) :
      can(regex("^arn:aws[a-z-]*:dynamodb:[a-z0-9-]+:[0-9]{12}:table/[A-Za-z0-9_.-]{3,255}$", arn))
    ])
    error_message = "Every worker_role.dynamodb_access entry must be a table ARN of the form arn:aws:dynamodb:<region>:<account>:table/<name>. Pass the table itself, not an index or stream ARN: the module adds /index/* and /stream/* for you."
  }
}

variable "tracing_mode" {
  description = "X-Ray tracing mode, Active or PassThrough, for every function. Null, the default, leaves the block out, which the service reads as PassThrough. When set, every execution role gets xray:PutTraceSegments, PutTelemetryRecords, GetSamplingRules and GetSamplingTargets."
  type        = string
  default     = null

  validation {
    condition     = var.tracing_mode == null || contains(["Active", "PassThrough"], coalesce(var.tracing_mode, "Active"))
    error_message = "tracing_mode must be Active, PassThrough, or null."
  }
}

variable "vpc_config" {
  description = "Run every function in a VPC. Null, the default, leaves them outside one. When set, every execution role gets the network interface actions of AWSLambdaVPCAccessExecutionRole inline, before the functions are created."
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

variable "log_retention_days" {
  description = "Retention in days of every log group this module creates: the API function's, each worker's and the pruner's. 0 means never expire."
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

variable "prune_versions" {
  description = "Create the version pruner: a small function that deletes published versions of the API function and every worker that no alias points at, keeping the newest prune_keep_versions for rollback and anything newer than the newest aliased version. It runs on prune_schedule_expression whoever moves the aliases, and with code_delivery terraform also after every apply that moves one."
  type        = bool
  default     = true
}

variable "prune_keep_versions" {
  description = "How many of the newest published versions the pruner keeps on each function whether or not an alias points at them, so a rollback has somewhere to go. Aliased versions are kept on top of these."
  type        = number
  default     = 3

  validation {
    condition     = var.prune_keep_versions >= 0 && floor(var.prune_keep_versions) == var.prune_keep_versions
    error_message = "prune_keep_versions must be a whole number, 0 or more."
  }
}

variable "pruner_function_name" {
  description = "Name of the version pruner function and its role. Null for <name>-prune."
  type        = string
  default     = null

  validation {
    condition     = var.pruner_function_name == null || can(regex("^[A-Za-z0-9_-]{1,64}$", coalesce(var.pruner_function_name, "x")))
    error_message = "pruner_function_name must be 1 to 64 characters of letters, digits, hyphens and underscores."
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

variable "description" {
  description = "Description shown on the API function. Null for none."
  type        = string
  default     = null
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

variable "log_format" {
  description = "Format Lambda writes its platform logs in for every function, JSON or Text."
  type        = string
  default     = "JSON"

  validation {
    condition     = contains(["JSON", "Text"], var.log_format)
    error_message = "log_format must be JSON or Text."
  }
}

variable "application_log_level" {
  description = "Minimum application log level Lambda forwards for every function. Only meaningful with log_format JSON."
  type        = string
  default     = null

  validation {
    condition     = var.application_log_level == null || contains(["TRACE", "DEBUG", "INFO", "WARN", "ERROR", "FATAL"], coalesce(var.application_log_level, "INFO"))
    error_message = "application_log_level must be one of TRACE, DEBUG, INFO, WARN, ERROR, FATAL, or null."
  }
}

variable "system_log_level" {
  description = "Minimum platform log level Lambda forwards for every function. Only meaningful with log_format JSON."
  type        = string
  default     = null

  validation {
    condition     = var.system_log_level == null || contains(["DEBUG", "INFO", "WARN"], coalesce(var.system_log_level, "INFO"))
    error_message = "system_log_level must be one of DEBUG, INFO, WARN, or null."
  }
}

variable "alias_name" {
  description = "Name of the alias every published version is promoted to, on the API function and every worker alike. The HTTP API integration and the warm ping invoke it, never the unqualified function."
  type        = string
  default     = "live"

  validation {
    condition     = can(regex("^[a-zA-Z0-9_-]{1,128}$", var.alias_name)) && !can(regex("^[0-9]+$", var.alias_name))
    error_message = "alias_name must be 1 to 128 letters, digits, hyphens and underscores, and not all digits, which Lambda reserves for version numbers."
  }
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

variable "prune_schedule_expression" {
  description = "EventBridge schedule the version pruner also runs on, catching a version published outside Terraform or an apply whose prune call failed."
  type        = string
  default     = "rate(1 day)"

  validation {
    condition     = can(regex("^(rate|cron)\\(.+\\)$", var.prune_schedule_expression))
    error_message = "prune_schedule_expression must be a rate(...) or cron(...) expression."
  }
}

variable "tags" {
  description = "Extra tags on every resource this module creates, on top of the provider's default_tags."
  type        = map(string)
  default     = {}
}

variable "bootstrap_package" {
  description = <<-EOT
    What code_delivery ci creates each function from before its first deploy.
      placeholder  the default. A small zip the module builds locally and uploads with the
                   CreateFunction call itself, so the first apply needs no object in S3 and can
                   land in the same PR as the product's zip CI. A Web Adapter function gets a
                   server that passes the adapter's readiness probe and answers every invocation
                   with 503, or drops an event on the pass-through path so its source retries it;
                   a Python handler raises. Nothing it serves looks deployed.
      artifact     the object at artifact.s3_bucket/artifact.s3_key, which must already exist:
                   for a product that wants its real code on day one, seeded by the
                   python-lambda-zip workflow's seed-bootstrap-key.
    Either way Terraform ignores the code once the function exists, so switching it, or the
    deploy job replacing the code, changes nothing on an existing function. Ignored under
    code_delivery terraform, which always reads artifact.
  EOT
  type        = string
  default     = "placeholder"

  validation {
    condition     = contains(["placeholder", "artifact"], var.bootstrap_package)
    error_message = "bootstrap_package must be placeholder or artifact."
  }
}

variable "check_live_alias" {
  description = <<-EOT
    Under code_delivery ci, read the API alias's live version on every plan and warn when its memory,
    timeout, runtime, handler, architectures, layers, ephemeral storage or environment differ from
    this configuration. Terraform updates $LATEST only, so such a change serves only once the deploy
    job next publishes. The warning names the fields and asks for a deploy re-run. A failed read,
    as before the function exists, is a warning too and never blocks the plan. Set false in a root's
    own terraform tests that mock the provider without overriding data.aws_lambda_function.api_live.
  EOT
  type        = bool
  default     = true
}

variable "publish_settings_changes" {
  description = <<-EOT
    Under code_delivery ci, make an apply that changes a function's settings (environment, memory,
    timeout, layers, handler, runtime, role, tracing, logging, ephemeral storage, SnapStart or VPC)
    publish a version and move that function's aliases to it, without a deploy. A small function the
    module creates does it, once per changed function, and only when $LATEST holds the same code the
    aliases serve. It waits up to five minutes for a running deploy or traffic shift to finish, and
    the new API version must answer the warm ping event before the alias moves. When it cannot
    publish, the apply fails, the aliases stay where they were and the next apply tries again. The
    code already serving picks up the new settings, so remove a variable only after the code that
    reads it is gone. Off by default, which creates nothing and changes no plan.
  EOT
  type        = bool
  default     = false
  nullable    = false

  validation {
    condition     = !var.publish_settings_changes || var.code_delivery == "ci"
    error_message = "publish_settings_changes needs code_delivery ci: under terraform delivery every apply already publishes and moves the aliases."
  }
}

variable "settings_publisher_function_name" {
  description = "Name of the settings publisher function and its role. Null for <name>-settings."
  type        = string
  default     = null

  validation {
    condition     = var.settings_publisher_function_name == null || can(regex("^[A-Za-z0-9_-]{1,64}$", coalesce(var.settings_publisher_function_name, "x")))
    error_message = "settings_publisher_function_name must be 1 to 64 characters of letters, digits, hyphens and underscores."
  }
}

variable "canary_enabled" {
  description = <<-EOT
    Create a CodeDeploy Lambda application, deployment group and deployment config for the API
    alias, with CloudWatch alarms on its error rate and p99 duration, so the deploy job can shift
    traffic to a new version by canary_steps through a weighted alias instead of moving the alias
    at once. CodeDeploy rolls the alias back to the old version the moment any alarm in the group
    fires during the shift. The deploy job starts the deployment; see the canary output. Needs
    code_delivery ci. Off by default, which creates nothing and changes no plan.
  EOT
  type        = bool
  default     = false

  validation {
    condition     = !var.canary_enabled || var.code_delivery == "ci"
    error_message = "canary_enabled needs code_delivery ci: under terraform delivery each apply moves the alias itself, so there is no deploy for CodeDeploy to shift."
  }
}

variable "canary_steps" {
  description = <<-EOT
    How a canary deployment shifts the API alias to a new version.
      type              canary, the default: percentage of traffic for interval_minutes, then
                        the rest at once; or linear: percentage more every interval_minutes
                        until all of it has moved
      percentage        whole percent of traffic per step, 1 to 99
      interval_minutes  minutes between steps, 1 to 2880; alarms are watched throughout and
                        roll back as soon as one fires, not at the end of the interval
  EOT
  type = object({
    type             = optional(string, "canary")
    percentage       = optional(number, 10)
    interval_minutes = optional(number, 5)
  })
  default  = {}
  nullable = false

  validation {
    condition     = contains(["canary", "linear"], var.canary_steps.type)
    error_message = "canary_steps.type must be canary or linear."
  }

  validation {
    condition     = floor(var.canary_steps.percentage) == var.canary_steps.percentage && var.canary_steps.percentage >= 1 && var.canary_steps.percentage <= 99
    error_message = "canary_steps.percentage must be a whole number from 1 to 99."
  }

  validation {
    condition     = floor(var.canary_steps.interval_minutes) == var.canary_steps.interval_minutes && var.canary_steps.interval_minutes >= 1 && var.canary_steps.interval_minutes <= 2880
    error_message = "canary_steps.interval_minutes must be a whole number from 1 to 2880."
  }
}

variable "canary_alarm_thresholds" {
  description = <<-EOT
    The alarms on the API alias that roll a canary deployment back. Both read the alias's own
    metrics (FunctionName and Resource <function>:<alias>), so they cover the old and new versions
    while traffic is split.
      error_rate_percent  Lambda Errors over Invocations above this percent, 0 to 100
      p99_alarm           false creates no latency alarm
      p99_duration_ms     p99 Duration above this many milliseconds, 1 to 900000. The default
                          stays clear of the new version's cold starts
      period_seconds      metric period, 10, 30 or a multiple of 60
      evaluation_periods  consecutive breaching periods before an alarm fires, 1 to 10
    Lambda Errors count unhandled failures only: a Web Adapter app's 5xx responses succeed as
    invocations. Pass the API's 5xx alarm in canary_alarm_names to roll back on those too.
  EOT
  type = object({
    error_rate_percent = optional(number, 5)
    p99_alarm          = optional(bool, true)
    p99_duration_ms    = optional(number, 10000)
    period_seconds     = optional(number, 60)
    evaluation_periods = optional(number, 1)
  })
  default  = {}
  nullable = false

  validation {
    condition     = var.canary_alarm_thresholds.error_rate_percent >= 0 && var.canary_alarm_thresholds.error_rate_percent <= 100
    error_message = "canary_alarm_thresholds.error_rate_percent must be from 0 to 100."
  }

  validation {
    condition     = var.canary_alarm_thresholds.p99_duration_ms >= 1 && var.canary_alarm_thresholds.p99_duration_ms <= 900000
    error_message = "canary_alarm_thresholds.p99_duration_ms must be from 1 to 900000."
  }

  validation {
    condition     = contains([10, 30], var.canary_alarm_thresholds.period_seconds) || (var.canary_alarm_thresholds.period_seconds >= 60 && var.canary_alarm_thresholds.period_seconds % 60 == 0)
    error_message = "canary_alarm_thresholds.period_seconds must be 10, 30 or a multiple of 60."
  }

  validation {
    condition     = floor(var.canary_alarm_thresholds.evaluation_periods) == var.canary_alarm_thresholds.evaluation_periods && var.canary_alarm_thresholds.evaluation_periods >= 1 && var.canary_alarm_thresholds.evaluation_periods <= 10
    error_message = "canary_alarm_thresholds.evaluation_periods must be a whole number from 1 to 10."
  }
}

variable "canary_alarm_names" {
  description = "Further CloudWatch alarm names in this account and region that roll a canary deployment back, such as the HTTP API's 5xx alarm. At most 8, as CodeDeploy watches 10 alarms per deployment group and the module adds up to 2."
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = length(var.canary_alarm_names) <= 8 && alltrue([for name in var.canary_alarm_names : length(name) >= 1 && length(name) <= 255])
    error_message = "canary_alarm_names takes at most 8 alarm names of 1 to 255 characters."
  }
}
