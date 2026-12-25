class A < CarrierWave::Uploader::Base
  storage :aws
  mount_base64_uploader :a, B
  version :thumb
  store_in_background :a
  include CarrierWave::MiniMagick
end
