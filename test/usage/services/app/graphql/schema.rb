class Schema < GraphQL::Schema
  use GraphQL::Batch
end
class Upload < GraphQL::Schema::Mutation
  argument :file, ApolloUploadServer::Upload, required: true
end
