class ASerializer < Oj::Serializer
end
class BSerializer < Panko::Serializer
end
class CSerializer
  include JSONAPI::Serializer
end
class DSerializer
  include FastJsonapi::ObjectSerializer
end
class ESerializer < ActiveModel::Serializer
end
class FRepresenter < Representable::Decorator
end
class GRepresenter < Roar::Decorator
end
class HResource
  include Alba::Resource
end
