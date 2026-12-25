require 'bigdecimal'
require_relative 'bigdecimal_to_d'

value = BigDecimal('1').to_d
raise "unexpected class #{value.class}" unless value.is_a?(BigDecimal)
