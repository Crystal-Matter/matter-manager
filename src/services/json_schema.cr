require "json"

module App
  # Validates bridge configuration against the subset of JSON Schema that bridge
  # manifests use: type, properties, required, additionalProperties, items, enum,
  # const, pattern, minLength, maxLength, minimum, maximum, minItems, maxItems and
  # oneOf/anyOf. `"x-secret": true` marks values hidden from people who can only view.
  struct JSONSchema
    MASK = "********"

    getter schema : JSON::Any

    def initialize(@schema : JSON::Any)
    end

    def self.parse(text : String) : JSONSchema
      new(JSON.parse(text))
    end

    # Every problem with the value, as `path: message`, empty when it's valid
    def validate(value : JSON::Any) : Array(String)
      errors = [] of String
      check(@schema, value, "$", errors)
      errors
    end

    def valid?(value : JSON::Any) : Bool
      validate(value).empty?
    end

    private def check(schema : JSON::Any, value : JSON::Any, path : String, errors : Array(String)) : Nil
      return unless rules = schema.as_h?

      if options = rules["oneOf"]?.try(&.as_a?) || rules["anyOf"]?.try(&.as_a?)
        matching = options.count { |option| JSONSchema.new(option).valid?(value) }
        errors << "#{path}: doesn't match any of the allowed forms" if matching.zero?
      end

      if type = rules["type"]?
        types = type.as_a?.try(&.map(&.as_s)) || [type.as_s]
        unless types.any? { |name| type_matches?(name, value) }
          errors << "#{path}: must be #{types.join(" or ")}"
          return
        end
      end

      if allowed = rules["enum"]?.try(&.as_a?)
        errors << "#{path}: must be one of #{allowed.map(&.to_json).join(", ")}" unless allowed.includes?(value)
      end
      if (constant = rules["const"]?) && constant != value
        errors << "#{path}: must be #{constant.to_json}"
      end

      case raw = value.raw
      when String
        check_string(rules, raw, path, errors)
      when Int64, Float64
        check_number(rules, raw.to_f, path, errors)
      when Array
        check_array(rules, raw, path, errors)
      when Hash
        check_object(rules, raw, path, errors)
      end
    end

    private def check_string(rules, string : String, path : String, errors : Array(String)) : Nil
      if (min = rules["minLength"]?.try(&.as_i?)) && string.size < min
        errors << "#{path}: must be at least #{min} characters"
      end
      if (max = rules["maxLength"]?.try(&.as_i?)) && string.size > max
        errors << "#{path}: must be at most #{max} characters"
      end
      if (pattern = rules["pattern"]?.try(&.as_s?)) && !Regex.new(pattern).matches?(string)
        errors << "#{path}: must match #{pattern}"
      end
    end

    private def check_number(rules, number : Float64, path : String, errors : Array(String)) : Nil
      if (min = rules["minimum"]?.try { |limit| limit.as_f? || limit.as_i?.try(&.to_f) }) && number < min
        errors << "#{path}: must be at least #{format(min)}"
      end
      if (max = rules["maximum"]?.try { |limit| limit.as_f? || limit.as_i?.try(&.to_f) }) && number > max
        errors << "#{path}: must be at most #{format(max)}"
      end
    end

    private def check_array(rules, items : Array(JSON::Any), path : String, errors : Array(String)) : Nil
      if (min = rules["minItems"]?.try(&.as_i?)) && items.size < min
        errors << "#{path}: needs at least #{min} entries"
      end
      if (max = rules["maxItems"]?.try(&.as_i?)) && items.size > max
        errors << "#{path}: allows at most #{max} entries"
      end
      if item_schema = rules["items"]?
        items.each_with_index { |item, index| check(item_schema, item, "#{path}[#{index}]", errors) }
      end
    end

    private def check_object(rules, object : Hash(String, JSON::Any), path : String, errors : Array(String)) : Nil
      properties = rules["properties"]?.try(&.as_h?) || {} of String => JSON::Any
      rules["required"]?.try(&.as_a?).try &.each do |name|
        errors << "#{path}.#{name.as_s}: is required" unless object.has_key?(name.as_s)
      end
      object.each do |key, item|
        if property = properties[key]?
          check(property, item, "#{path}.#{key}", errors)
        elsif additional = rules["additionalProperties"]?
          if additional.as_bool? == false
            errors << "#{path}.#{key}: isn't a known setting"
          elsif additional.as_h?
            check(additional, item, "#{path}.#{key}", errors)
          end
        end
      end
    end

    private def type_matches?(name : String, value : JSON::Any) : Bool
      case name
      when "object"  then !value.as_h?.nil?
      when "array"   then !value.as_a?.nil?
      when "string"  then !value.as_s?.nil?
      when "integer" then value.raw.is_a?(Int64) || (value.raw.is_a?(Float64) && value.as_f == value.as_f.round)
      when "number"  then value.raw.is_a?(Int64) || value.raw.is_a?(Float64)
      when "boolean" then value.raw.is_a?(Bool)
      when "null"    then value.raw.nil?
      else                true
      end
    end

    private def format(number : Float64) : String
      number == number.round ? number.to_i64.to_s : number.to_s
    end

    # The value with secrets replaced by `MASK`
    def mask(value : JSON::Any) : JSON::Any
      transform(@schema, value) { |_| JSON::Any.new(MASK) }
    end

    # The value with masked secrets restored from the stored value, so a form that
    # was shown masked can be saved without retyping every secret
    def unmask(value : JSON::Any, stored : JSON::Any) : JSON::Any
      restore(@schema, value, stored)
    end

    private def transform(schema : JSON::Any, value : JSON::Any, &block : JSON::Any -> JSON::Any) : JSON::Any
      rules = schema.as_h? || return value
      return yield(value) if rules["x-secret"]?.try(&.as_bool?) && !value.raw.nil?

      if (hash = value.as_h?) && (properties = rules["properties"]?.try(&.as_h?))
        JSON::Any.new(hash.to_h { |key, item| {key, properties[key]?.try { |prop| transform(prop, item, &block) } || item} })
      elsif (array = value.as_a?) && (items = rules["items"]?)
        JSON::Any.new(array.map { |item| transform(items, item, &block) })
      else
        value
      end
    end

    private def restore(schema : JSON::Any, value : JSON::Any, stored : JSON::Any?) : JSON::Any
      rules = schema.as_h? || return value
      if rules["x-secret"]?.try(&.as_bool?) && value.as_s? == MASK
        return stored || JSON::Any.new(nil)
      end

      if (hash = value.as_h?) && (properties = rules["properties"]?.try(&.as_h?))
        previous = stored.try(&.as_h?)
        JSON::Any.new(hash.to_h { |key, item| {key, properties[key]?.try { |prop| restore(prop, item, previous.try(&.[key]?)) } || item} })
      elsif (array = value.as_a?) && (items = rules["items"]?)
        previous = stored.try(&.as_a?)
        JSON::Any.new(array.map_with_index { |item, index| restore(items, item, matching_item(previous, item, index)) })
      else
        value
      end
    end

    # list entries are matched by their `host`, `id` or `name` so reordering a list
    # doesn't move a secret to the wrong entry, falling back to the same position
    private def matching_item(previous : Array(JSON::Any)?, item : JSON::Any, index : Int32) : JSON::Any?
      return unless previous
      if fields = item.as_h?
        {"id", "host", "name"}.each do |key|
          next unless identity = fields[key]?
          if found = previous.find { |entry| entry.as_h?.try(&.[key]?) == identity }
            return found
          end
        end
      end
      previous[index]?
    end
  end
end
