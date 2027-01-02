# frozen_string_literal: true

require "active_support/concern"
require "active_support/core_ext/array/extract_options"
require "active_support/core_ext/object/deep_dup"
require "active_support/deprecation/reporting"

module MoneyRails
  module ActiveRecord
    module Monetizable
      class ReadOnlyCurrencyException < MoneyRails::Error; end
      extend ActiveSupport::Concern

      # Class-level hooks that need Active Record. Plain ActiveModel objects have
      # neither `write_attribute` nor `after_save`, so they skip them.
      module PersistenceHooks
        private

        def define_subunit_writer(mod, name, subunit_name)
          return unless method_defined?(:write_attribute) || private_method_defined?(:write_attribute)

          mod.module_eval do
            define_method "#{subunit_name}=" do |value|
              instance_variable_set "@#{name}_money_before_type_cast", nil
              write_attribute(subunit_name, value)
            end
          end
        end

        def reset_before_type_cast_after_save(name)
          return unless respond_to?(:after_save)

          after_save do
            instance_variable_set "@#{name}_money_before_type_cast", nil
          end
        end
      end

      module Introspection
        private

        def monetized_attribute_details
          monetization_configs.each_with_object({}.with_indifferent_access) do |(name, config), details|
            subunit_name, currency_name, options = config
            details[name] = {
              subunit_column: subunit_name,
              currency_column: (currency_name if currency_reader?(currency_name)),
              options: options.deep_dup,
            }
          end
        end

        def monetization_configs
          configs = @monetization_configs || {}
          return configs unless superclass.respond_to?(:monetized_attributes)

          configs.merge(superclass.send(:monetization_configs))
        end

        # Mirrors the `respond_to?` check in `currency_for`. Active Record may not have
        # generated the column readers yet, so the table is consulted as well.
        def currency_reader?(name)
          return false if name.blank?

          public_method_defined?(name) || (respond_to?(:table_exists?) && table_exists? && has_attribute?(name))
        end
      end

      module ClassMethods
        include PersistenceHooks
        include Introspection

        MODULE_NAME = :DynamicMoneyAttributes

        def monetized_attributes(details: false)
          return monetized_attribute_details if details

          monetized_attributes = @monetized_attributes || {}.with_indifferent_access

          if superclass.respond_to?(:monetized_attributes)
            monetized_attributes.merge(superclass.monetized_attributes)
          else
            monetized_attributes
          end
        end

        def monetize(*fields)
          options = fields.extract_options!

          fields.each do |field|
            # Stringify model field name
            subunit_name = field.to_s

            if options[:field_currency] || options[:target_name] || options[:model_currency]
              ActiveSupport::Deprecation.warn("You are using the old " \
                                              "argument keys of the monetize command! Instead use :as, " \
                                              ":with_currency or :with_model_currency")
            end

            name = options[:as] || options[:target_name] || nil

            # Form target name for the money backed ActiveModel field:
            # if a target name is provided then use it
            # if there is a "{column.postfix}" suffix then just remove it to create the target name
            # if none of the previous is the case then use a default suffix
            if name
              name = name.to_s

              # Check if the options[:as] parameter is not the same as subunit_name
              # which would result in stack overflow
              if name == subunit_name
                raise ArgumentError, "monetizable attribute name cannot be the same as options[:as] parameter"
              end

            elsif /#{MoneyRails::Configuration.amount_column[:postfix]}$/.match?(subunit_name)
              name = subunit_name.sub(/#{MoneyRails::Configuration.amount_column[:postfix]}$/, "")
            else
              raise ArgumentError, "Unable to infer the name of the monetizable attribute for '#{subunit_name}'. " \
                                   "Expected amount column postfix is '#{MoneyRails::Configuration.amount_column[:postfix]}'. " \
                                   "Use :as option to explicitly specify the name or change the amount column postfix in the initializer."
            end

            # Optional accessor to be run on an instance to detect currency
            instance_currency_name =
              options[:with_model_currency] ||
              options[:model_currency] ||
              MoneyRails::Configuration.currency_column[:column_name]

            # Infer currency column from name and postfix
            if !instance_currency_name && MoneyRails::Configuration.currency_column[:postfix].present?
              instance_currency_name = "#{name}#{MoneyRails::Configuration.currency_column[:postfix]}"
            end

            instance_currency_name &&= instance_currency_name.to_s

            # This attribute allows per column currency values
            # Overrides row and default currency
            field_currency_name =
              options[:with_currency] ||
              options[:field_currency] ||
              nil

            # Create a reverse mapping of the monetized attributes
            track_monetized_attribute name, subunit_name, instance_currency_name, options

            # Include numericality validations if needed.
            # There are two validation options:
            #
            # 1. Subunit field validation (e.g. cents should be > 100)
            # 2. Money field validation (e.g. euros should be > 10)
            #
            # All the options which are available for Rails numericality
            # validation, are also available for both types.
            # E.g.
            #   monetize :price_in_a_range_cents, allow_nil: true,
            #     subunit_numericality: {
            #       greater_than_or_equal_to: 0,
            #       less_than_or_equal_to: 10000,
            #     },
            #     numericality: {
            #       greater_than_or_equal_to: 0,
            #       less_than_or_equal_to: 100,
            #       message: "must be greater than zero and less than $100"
            #     }
            #
            # To disable validation entirely, use :disable_validation, E.g:
            #   monetize :price_in_a_range_cents, disable_validation: true
            if (validation_enabled = MoneyRails.include_validations && !options[:disable_validation])

              # This is a validation for the subunit
              if (subunit_numericality = options.fetch(:subunit_numericality, true))
                validates subunit_name, {
                  allow_nil: options[:allow_nil],
                  numericality: subunit_numericality,
                }
              end

              # Allow only Money objects or Numeric values!
              if (numericality = options.fetch(:numericality, true))
                validates name.to_sym, {
                  allow_nil: options[:allow_nil],
                  "money_rails/active_model/money" => numericality,
                }
              end
            end

            if const_defined?(MODULE_NAME, false)
              mod = const_get(MODULE_NAME)
            else
              mod = const_set(MODULE_NAME, Module.new)
              include mod
            end

            mod.module_eval do
              # Getter for monetized attribute
              define_method name do |*args, **kwargs|
                read_monetized name, subunit_name, options, *args, **kwargs
              end

              # Setter for monetized attribute
              define_method "#{name}=" do |value|
                write_monetized name, subunit_name, value, validation_enabled, instance_currency_name, options
              end
            end

            # Ensure that the before_type_cast value is cleared when setting
            # the subunit value directly
            define_subunit_writer(mod, name, subunit_name) if validation_enabled

            # Currency getter
            define_method "currency_for_#{name}" do
              currency_for name, instance_currency_name, field_currency_name
            end

            attr_reader "#{name}_money_before_type_cast"

            # Hook to ensure the reset of before_type_cast attr
            # TODO: think of a better way to avoid this
            reset_before_type_cast_after_save(name)
          end
        end

        def register_currency(currency_name)
          # Lookup the given currency_name and raise exception if
          # no currency is found
          currency_object = Money::Currency.find currency_name
          raise(ArgumentError, "Can't find #{currency_name} currency code") unless currency_object

          class_eval do
            @currency = currency_object
            class << self
              attr_reader :currency
            end
          end
        end

        private

        def track_monetized_attribute(name, value, instance_currency_name, options)
          unless /\A[[:alpha:]_][[:alnum:]_]*\z/.match?(name)
            raise ArgumentError,
                  "'#{name}' is not a valid monetizable attribute name. " \
                  "Use :as option to set a valid Ruby method name"
          end

          @monetized_attributes ||= {}.with_indifferent_access

          if @monetized_attributes[name].present?
            raise ArgumentError, "#{self} already has a monetized attribute called '#{name}'"
          end

          @monetized_attributes[name] = value
          (@monetization_configs ||= {})[name] = [value, instance_currency_name, options]
        end
      end

      def read_monetized(name, subunit_name, options = nil, *args, **kwargs)
        # Ruby 2.x compatibility
        if options.nil?
          options = kwargs
          kwargs = {}
        end

        amount =
          if kwargs.any?
            public_send(subunit_name, *args, **kwargs)
          else
            # Ruby 2.x does not allow empty kwargs
            public_send(subunit_name, *args)
          end

        return if amount.nil? && options[:allow_nil]

        # Get the currency object
        attr_currency = public_send("currency_for_#{name}")

        # Get the cached value
        memoized = instance_variable_get("@#{name}")

        # Dont create a new Money instance if the values haven't been changed.
        if memoized && memoized.cents == amount
          if memoized.currency == attr_currency
            result = memoized
          else
            memoized_amount = memoized.amount.to_money(attr_currency)
            write_monetized_subunit(subunit_name, memoized_amount.cents) if monetized_subunit?(subunit_name)
            # Cache the value (it may be nil)
            result = instance_variable_set("@#{name}", memoized_amount)
          end
        elsif amount.present?
          # If amount is NOT nil (or empty string) load the amount in a Money
          amount = Money.new(amount, attr_currency)

          # Cache the value (it may be nil)
          result = instance_variable_set("@#{name}", amount)
        end

        if MoneyRails::Configuration.preserve_user_input
          value_before_type_cast = instance_variable_get "@#{name}_money_before_type_cast"
          if errors.key?(name.to_sym)
            result.define_singleton_method(:to_s) { value_before_type_cast }
            result.define_singleton_method(:format) { |_| value_before_type_cast }
          end
        end

        result
      end

      def write_monetized(name, subunit_name, value, validation_enabled, instance_currency_name, options)
        # Keep before_type_cast value as a reference to original input
        instance_variable_set "@#{name}_money_before_type_cast", value

        # Use nil or get a Money object
        if options[:allow_nil] && value.blank?
          money = nil
        elsif value.is_a?(Money)
          money = value
        else
          begin
            money = value.to_money(public_send("currency_for_#{name}"))
          rescue NoMethodError
            return nil
          rescue Money::Currency::UnknownCurrency, Monetize::ParseError => e
            raise MoneyRails::Error, e.message if MoneyRails.raise_error_on_money_parsing

            return nil
          end
        end

        # Update cents
        if !validation_enabled || !respond_to?(:write_attribute, true)
          # We haven't defined our own subunit writer (or the object is not
          # persisted by Active Record), so we can invoke the regular writer,
          # which works with store_accessors and plain attribute writers
          public_send("#{subunit_name}=", money.try(:cents))
        elsif self.class.attribute_aliases.key?(subunit_name)
          # If the attribute is aliased, make sure we write to the original
          # attribute name or an error will be raised.
          original_name = self.class.attribute_aliases[subunit_name.to_s]
          write_attribute(original_name, money.try(:cents))
        else
          write_attribute(subunit_name, money.try(:cents))
        end

        if (money_currency = money.try(:currency))
          # Update currency iso value if there is an instance currency attribute
          if instance_currency_name.present? && respond_to?("#{instance_currency_name}=")
            public_send("#{instance_currency_name}=", money_currency.iso_code)
          else
            current_currency = public_send("currency_for_#{name}")
            if current_currency != money_currency.id
              raise ReadOnlyCurrencyException, "Can't change readonly currency '#{current_currency}' to '#{money_currency}' for field '#{name}'" if MoneyRails.raise_error_on_money_parsing

              return nil
            end
          end
        end

        # Save and return the new Money object
        instance_variable_set "@#{name}", money
      end

      # Whether the subunit can be rewritten with the converted amount: a stored
      # attribute on Active Record, a plain writer on other ActiveModel objects.
      def monetized_subunit?(subunit_name)
        if respond_to?(:has_attribute?)
          has_attribute?(subunit_name)
        else
          respond_to?("#{subunit_name}=")
        end
      end

      def write_monetized_subunit(subunit_name, cents)
        if respond_to?(:write_attribute, true)
          write_attribute(subunit_name, cents)
        else
          public_send("#{subunit_name}=", cents)
        end
      end
      private :monetized_subunit?, :write_monetized_subunit

      def currency_for(_name, instance_currency_name, field_currency_name)
        if instance_currency_name.present? &&
           respond_to?(instance_currency_name) &&
           Money::Currency.find(public_send(instance_currency_name))
          Money::Currency.find(public_send(instance_currency_name))
        elsif field_currency_name.respond_to?(:call)
          Money::Currency.find(field_currency_name.call(self))
        elsif field_currency_name
          Money::Currency.find(field_currency_name)
        elsif self.class.respond_to?(:currency)
          self.class.currency
        else
          Money.default_currency
        end
      end
    end
  end
end
