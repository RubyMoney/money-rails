# frozen_string_literal: true

require "spec_helper"

if defined? ActiveRecord
  describe MoneyRails::ActiveRecord::Monetizable do
    describe ".monetized_attributes" do
      it "adds methods to the inheritance chain" do
        my_class = Class.new(ActiveRecord::Base) do
          self.table_name = :products
          monetize :price_cents
          attr_reader :side_effect

          def price=(value)
            @side_effect = true
            super
          end
        end

        p = my_class.new(price: 10)
        expect(p.price).to eq Money.new(10_00)
        expect(p.side_effect).to be_truthy
      end

      it "is inherited by subclasses" do
        sub_class = Class.new(Product)
        assert_monetized_attributes(
          sub_class.monetized_attributes,
          Product.monetized_attributes,
        )
      end

      it "is inherited by subclasses with new monetized attribute" do
        inherited_class = Class.new(Product) do
          monetize :special_price_cents
        end

        assert_monetized_attributes(
          inherited_class.monetized_attributes,
          Product.monetized_attributes.merge(special_price: "special_price_cents"),
        )
      end

      context "with details: true" do
        let(:details) { Product.monetized_attributes(details: true) }

        it "returns the subunit column, currency column and options" do
          expect(Transaction.monetized_attributes(details: true)[:optional_amount]).to eq(
            "subunit_column" => "optional_amount_cents",
            "currency_column" => "currency",
            "options" => { "with_model_currency" => :currency, "allow_nil" => true },
          )
        end

        it "lists the same attributes as the default form" do
          expect(details.transform_values { |detail| detail[:subunit_column] }).to eq(Product.monetized_attributes)
        end

        it "resolves the currency column from :with_model_currency or the postfix" do
          expect(details[:sale_price][:currency_column]).to eq("sale_price_currency_code")
          expect(details[:reduced_price][:currency_column]).to eq("reduced_price_currency")
        end

        it "has no currency column when the model does not have one" do
          expect(details[:price][:currency_column]).to be_nil
          expect(details[:bonus][:currency_column]).to be_nil
        end

        it "includes the attributes of the superclass" do
          inherited_class = Class.new(Product) do
            monetize :special_price_cents
          end

          expect(inherited_class.monetized_attributes(details: true).keys).to match_array(details.keys + ["special_price"])
        end

        it "resolves the currency column against the subclass of an abstract class" do
          abstract_class = Class.new(ActiveRecord::Base) do
            self.abstract_class = true
            monetize :amount_cents, with_model_currency: :currency
          end
          concrete_class = Class.new(abstract_class) { self.table_name = :transactions }

          expect(abstract_class.monetized_attributes(details: true)[:amount][:currency_column]).to be_nil
          expect(concrete_class.monetized_attributes(details: true)[:amount][:currency_column]).to eq("currency")
        end

        it "returns a copy of the options" do
          details[:price_in_a_range][:options][:numericality][:greater_than] = 50

          expect(Product.monetized_attributes(details: true)[:price_in_a_range][:options][:numericality][:greater_than]).to eq(0)
        end
      end

      def assert_monetized_attributes(monetized_attributes, expected_attributes)
        expect(monetized_attributes).to include expected_attributes
        expect(expected_attributes).to include monetized_attributes
        expect(monetized_attributes.size).to eql expected_attributes.size
        monetized_attributes.each_key do |key|
          expect(key.is_a?(String)).to be_truthy
        end
      end
    end
  end
end
