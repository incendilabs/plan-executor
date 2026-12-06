module Crucible
  module Tests
    # When a transaction assigns a new id to a POSTed entry, the server SHALL update references to that
    # entry elsewhere in the bundle (http://hl7.org/fhir/http.html#trules). References resolve against
    # Bundle.entry.fullUrl (http://hl7.org/fhir/bundle.html#references).
    # https://github.com/FirelyTeam/spark/issues/296
    class TransactionReferenceRemappingTest < BaseSuite

      def id
        'TransactionReferenceRemappingTest'
      end

      def description
        'Bundle processing - references to entries assigned a new id are updated #296'
      end

      def initialize(client1, client2 = nil)
        super(client1, client2)
        @tags.append('incendilabs')
        @category = { id: 'incendilabs', title: 'Incendilabs' }
        @supported_versions = [:stu3, :r4, :r4b, :r5]
      end

      def setup
        @created = Hash.new { |hash, key| hash[key] = [] }

        # A Patient that already exists on the server, for references to resources outside the bundle
        # and for conditional creates that match it.
        @existing_identifier = "i296-existing-#{SecureRandom.hex(6)}"
        existing = ResourceGenerator.minimal_patient(@existing_identifier, 'ReferenceRemapping', namespace: version_namespace)
        reply = @client.create(existing)
        assert_response_ok(reply)
        @existing_patient_id = reply.id
        @created[:Patient] << @existing_patient_id

        # Allow the server to index the Patient before conditional creates search for it.
        # This only applies if the server uses an asynchronous indexing process.
        sleep(0.2)
      end

      def teardown
        [:Observation, :Patient].each do |type|
          @created[type].compact.uniq.each { |id| @client.destroy(get_resource(type), id) }
        end
      end

      test 'I296_01', 'Relative reference to an entry with a RESTful fullUrl is updated to the assigned id' do
        metadata {
          links "#{BASE_SPEC_LINK}/http.html#trules"
          links "#{BASE_SPEC_LINK}/bundle.html#references"
          validates resource: nil, methods: ['transaction-system']
        }

        client_id = new_client_id
        patient_id, observation = post_patient_and_observation(patient_full_url(client_id), "Patient/#{client_id}", patient_id: client_id)

        assert_references_patient(observation.subject, patient_id)
      end

      test 'I296_02', 'Reference to an entry with a urn:uuid fullUrl is updated to the assigned id' do
        metadata {
          links "#{BASE_SPEC_LINK}/http.html#trules"
          links "#{BASE_SPEC_LINK}/bundle.html#references"
          validates resource: nil, methods: ['transaction-system']
        }

        full_url = "urn:uuid:#{SecureRandom.uuid}"
        patient_id, observation = post_patient_and_observation(full_url, full_url)

        assert_references_patient(observation.subject, patient_id)
      end

      test 'I296_03', 'Absolute reference equal to an entry fullUrl is updated to the assigned id' do
        metadata {
          links "#{BASE_SPEC_LINK}/http.html#trules"
          links "#{BASE_SPEC_LINK}/bundle.html#references"
          validates resource: nil, methods: ['transaction-system']
        }

        client_id = new_client_id
        full_url = patient_full_url(client_id)
        patient_id, observation = post_patient_and_observation(full_url, full_url, patient_id: client_id)

        assert_references_patient(observation.subject, patient_id)
      end

      test 'I296_04', 'Version-specific reference to an entry stays version-specific' do
        metadata {
          links "#{BASE_SPEC_LINK}/http.html#trules"
          links "#{BASE_SPEC_LINK}/bundle.html#references"
          validates resource: nil, methods: ['transaction-system']
        }

        client_id = new_client_id
        patient_id, observation = post_patient_and_observation(patient_full_url(client_id), "Patient/#{client_id}/_history/1", patient_id: client_id)

        reply = @client.read(get_resource(:Patient), patient_id)
        assert_response_ok(reply)
        version_id = reply.resource.meta.versionId

        reference = observation.subject.try(:reference)
        assert(reference =~ %r{(\A|/)Patient/#{Regexp.escape(patient_id)}/_history/#{Regexp.escape(version_id)}\z},
               "Expected Observation.subject to reference Patient/#{patient_id}/_history/#{version_id}, but found: #{reference.inspect}")
      end

      test 'I296_05', 'Reference to a resource outside the bundle is left untouched' do
        metadata {
          links "#{BASE_SPEC_LINK}/http.html#trules"
          validates resource: nil, methods: ['transaction-system']
        }

        client_id = new_client_id
        _, observation = post_patient_and_observation(patient_full_url(client_id), "Patient/#{@existing_patient_id}", patient_id: client_id)

        assert_references_patient(observation.subject, @existing_patient_id)
      end

      test 'I296_06', 'Reference to a conditional create that matches an existing resource is updated to that resource' do
        metadata {
          links "#{BASE_SPEC_LINK}/http.html#trules"
          links "#{BASE_SPEC_LINK}/http.html#ccreate"
          validates resource: nil, methods: ['transaction-system']
        }

        client_id = new_client_id
        if_none_exist = "identifier=http://projectcrucible.org|#{@existing_identifier}"
        _, observation = post_patient_and_observation(patient_full_url(client_id), "Patient/#{client_id}",
                                                      patient_id: client_id, if_none_exist: if_none_exist)

        assert_references_patient(observation.subject, @existing_patient_id)
      end

      private

      # Valid FHIR id the client gives the Patient; the server assigns its own id on POST.
      def new_client_id
        "i296-#{SecureRandom.hex(6)}"
      end

      def patient_full_url(id)
        @client.full_resource_url(resource: get_resource(:Patient), id: id)
      end

      # POSTs a Patient (identified by patient_full_url) and an Observation whose subject is subject_reference
      # in one transaction, then reads the Observation back from the server.
      # Returns the id the Patient was stored under (nil for a matched conditional create) and the stored Observation.
      def post_patient_and_observation(patient_full_url, subject_reference, patient_id: nil, if_none_exist: nil)
        patient = ResourceGenerator.minimal_patient("i296-#{SecureRandom.hex(6)}", 'ReferenceRemapping', namespace: version_namespace)
        patient.id = patient_id

        observation = ResourceGenerator.minimal_observation(namespace: version_namespace)
        observation.subject = get_resource(:Reference).new(reference: subject_reference)

        @client.begin_transaction
        @client.add_transaction_request('POST', nil, patient, if_none_exist).fullUrl = patient_full_url
        @client.add_transaction_request('POST', nil, observation).fullUrl = "urn:uuid:#{SecureRandom.uuid}"
        reply = @client.end_transaction

        assert((200..299).include?(reply.code), "Expected a successful transaction, but found status #{reply.code}", reply.body)
        assert_bundle_response(reply)
        assert_bundle_transactions_okay(reply)

        created_patient_id = id_from_response(reply, 'Patient')
        observation_id = id_from_response(reply, 'Observation')
        @created[:Patient] << created_patient_id unless created_patient_id == @existing_patient_id
        @created[:Observation] << observation_id
        assert(observation_id, 'Expected the transaction response to contain the location of the created Observation.', reply.body)

        reply = @client.read(get_resource(:Observation), observation_id)
        assert_response_ok(reply)

        [created_patient_id, reply.resource]
      end

      def id_from_response(reply, type)
        reply.resource.entry.each do |entry|
          id = FHIR::ResourceAddress.pull_out_id(type, entry.try(:response).try(:location))
          return id unless id.nil?
        end
        nil
      end

      def assert_references_patient(reference, patient_id)
        assert(patient_id, 'Expected the transaction response to contain the location of the Patient.')
        value = reference.try(:reference)
        # The server may return the reference relative or absolute; compare the trailing Patient/<id>.
        assert(value =~ %r{(\A|/)Patient/#{Regexp.escape(patient_id)}\z},
               "Expected Observation.subject to reference Patient/#{patient_id}, but found: #{value.inspect}")
      end

    end
  end
end
