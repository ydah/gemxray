class ItemDashboard < Administrate::BaseDashboard
end
ActiveAdmin.register(Item) { permit_params :a }
Trestle.resource(:items) { menu { item :items } }
