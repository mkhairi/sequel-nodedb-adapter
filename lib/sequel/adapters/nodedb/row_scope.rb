module Sequel
  module Adapters
    module NodeDB
      # The model plugins that read or delete rows start from the model's
      # dataset. A limit, a join or a group changes meaning inside such a
      # helper, and dropping it can return rows outside the dataset. So those
      # raise.
      module RowScope # :nodoc:
        # Returns `dataset` with its conditions in parentheses, or raises
        # ArgumentError. Conditions and an order pass. The helpers use their own
        # select list.
        def self.check(dataset, helper, limit_argument: false)
          if (clause = unsupported_clause(dataset))
            fix = if limit_argument && clause == "limit"
              "Use the limit: argument of #{helper}"
            else
              "Remove it from the dataset"
            end
            raise ArgumentError, "#{helper} cannot apply the #{clause} of the model's dataset. #{fix}"
          end

          # nullify overrides the methods that run SQL. The helpers run the SQL
          # text, so put the empty result into it.
          group_conditions(nullified?(dataset) ? dataset.where(false) : dataset)
        end

        # Sequel puts no parentheses around a delayed literal, such as
        # `Sequel.delay { Sequel.lit("a = 1 OR b = 2") }`. Without them, a
        # condition that a helper adds binds to the last branch only, and rows
        # outside it match.
        def self.group_conditions(dataset)
          where = dataset.opts[:where]
          where ? dataset.clone(where: Sequel.lit("(?)", where)) : dataset
        end
        private_class_method :group_conditions

        def self.unsupported_clause(dataset)
          opts = dataset.opts
          if opts[:sql] then "custom SQL"
          elsif opts[:limit] then "limit"
          elsif opts[:offset] then "offset"
          elsif dataset.joined_dataset? then "join"
          elsif opts[:group] then "group"
          elsif opts[:having] then "having"
          elsif opts[:distinct] then "distinct"
          elsif opts[:compounds] then "compound"
          elsif opts[:with] then "CTE"
          elsif opts[:lock] then "lock"
          elsif custom_from?(dataset) then "custom from"
          end
        end
        private_class_method :unsupported_clause

        def self.custom_from?(dataset)
          case dataset.opts[:from]
          in [Symbol | String | SQL::Identifier | SQL::QualifiedIdentifier] then false
          else true
          end
        end
        private_class_method :custom_from?

        def self.nullified?(dataset)
          Sequel::Dataset.const_defined?(:NullDataset) && dataset.is_a?(Sequel::Dataset::NullDataset)
        end
        private_class_method :nullified?
      end
    end
  end
end
