require "#{File.dirname(__FILE__)}/../test_helper"

class RealtimeEditorControllerTest < ActionController::TestCase
  fixtures :projects, :users, :email_addresses, :roles, :members, :member_roles,
           :trackers, :projects_trackers, :enabled_modules, :issue_statuses,
           :enumerations, :issues, :journals, :journal_details,
           :wikis, :wiki_pages, :wiki_contents, :wiki_content_versions

  KEY = 'issue:1:description'.freeze

  def setup
    Setting.plugin_redmine_realtime_editor = {}
    @request.session[:user_id] = 2
  end

  def sync(params = {})
    post :sync, params: { key: KEY, client_id: 'tab-a' }.merge(params)
    assert_response :success
    JSON.parse(@response.body)
  end

  def test_requires_login
    @request.session[:user_id] = nil
    post :sync, params: { key: KEY, client_id: 'tab-a', format: 'json' }
    assert_includes [401, 403], response.status
    assert_equal 0, RealtimeEditorDocument.count
  end

  def test_forbidden_without_permission
    @request.session[:user_id] = 7 # not a member of the private project of issue #4
    post :sync, params: { key: 'issue:4:description', client_id: 'tab-a' }
    assert_response :forbidden
    assert_equal 0, RealtimeEditorDocument.count
  end

  def test_forbidden_without_client_id
    post :sync, params: { key: KEY }
    assert_response :forbidden
  end

  def test_joining_returns_saved_text_and_empty_log
    json = sync
    assert_equal 1, json['epoch']
    assert_equal Issue.find(1).description, json['saved_text']
    assert_equal [], json['updates']
    assert_equal 0, json['last_seq']
    assert_equal [], json['presences']
    assert_nil json['synced_version']
  end

  def test_seed_then_exchange_updates_between_two_clients
    sync
    json = sync(epoch: 1, since: 0, seed: 'U0VFRA==')
    assert_equal true, json['seeded']
    assert_equal 1, json['last_seq']
    assert_equal ['U0VFRA=='], json['updates'].pluck('data')
    assert_nil json['saved_text']

    b = sync(client_id: 'tab-b')
    assert_equal %w[U0VFRA==], b['updates'].pluck('data')
    assert_equal 1, b['last_seq']
    assert_equal ['tab-a'], b['presences'].pluck('client_id')
    assert_equal 'John Smith', b['presences'].first['name']

    b = sync(client_id: 'tab-b', epoch: 1, since: 1, update: 'QQ==', presence: '1', typing: '1')
    assert_equal 2, b['last_seq']
    assert_equal [2], b['updates'].pluck('seq')

    a = sync(epoch: 1, since: 1, presence: '1')
    assert_equal ['QQ=='], a['updates'].pluck('data')
    assert_equal [true], a['presences'].pluck('typing')
    assert_equal [], sync(epoch: 1, since: 2)['updates']
  end

  def test_cursor_is_relayed_to_the_other_clients_as_is
    sync
    cursor = '{"anchor":{"type":null,"tname":"text","item":{"client":1,"clock":3},"assoc":0}}'
    sync(epoch: 1, since: 0, presence: '1', cursor: cursor)

    b = sync(client_id: 'tab-b')
    assert_equal [cursor], b['presences'].pluck('cursor')

    sync(epoch: 1, since: 0, presence: '1')
    assert_equal [nil], sync(client_id: 'tab-b', epoch: 1, since: 0, presence: '1')['presences'].pluck('cursor')

    sync(epoch: 1, since: 0, presence: '1', cursor: 'x' * (RealtimeEditorPresence::MAX_CURSOR_LENGTH + 1))
    assert_equal [nil], sync(client_id: 'tab-b', epoch: 1, since: 0, presence: '1')['presences'].pluck('cursor')
  end

  def test_second_seed_is_rejected_but_log_is_returned
    sync
    sync(epoch: 1, since: 0, seed: 'QQ==')
    json = sync(client_id: 'tab-b', epoch: 1, since: 0, seed: 'Qg==')
    assert_equal false, json['seeded']
    assert_equal ['QQ=='], json['updates'].pluck('data')
  end

  def test_epoch_change_replays_from_scratch
    sync
    sync(epoch: 1, since: 0, seed: 'QQ==')
    RealtimeEditorDocument.find_by(doc_key: KEY).reset!

    json = sync(epoch: 1, since: 1, update: 'Qg==')
    assert_equal 2, json['epoch']
    assert_equal true, json['epoch_changed']
    assert_nil json['reset_by']
    assert_equal Issue.find(1).description, json['saved_text']
    assert_equal [], json['updates'], 'update sent against the old epoch is dropped'
    assert_equal 0, json['last_seq']
  end

  def test_epoch_change_names_the_user_whose_save_caused_it
    Setting.plugin_redmine_realtime_editor = { 'notes_mode' => 'shared' }
    sync(key: 'issue:1:notes')
    RealtimeEditorDocument.find_by(doc_key: 'issue:1:notes').reset!(3)

    json = sync(key: 'issue:1:notes', epoch: 1, since: 0)
    assert_equal true, json['epoch_changed']
    assert_equal User.find(3).name, json['reset_by']
    assert_not_includes sync(key: 'issue:1:notes', epoch: 2, since: 0).keys, 'reset_by'
  end

  def test_private_notes_only_share_presence
    sync(key: 'issue:1:notes')
    json = sync(key: 'issue:1:notes', epoch: 1, since: 0, seed: 'QQ==', update: 'Qg==', presence: '1', typing: '1')
    assert_nil json['seeded']
    assert_equal [], json['updates']
    assert_equal 0, RealtimeEditorUpdate.count

    other = sync(key: 'issue:1:notes', client_id: 'tab-b')
    assert_equal [], other['updates']
    assert_equal([[2, true]], other['presences'].map { |p| [p['user_id'], p['typing']] })

    Setting.plugin_redmine_realtime_editor = { 'notes_mode' => 'shared' }
    json = sync(key: 'issue:1:notes', epoch: 1, since: 0, seed: 'QQ==')
    assert_equal true, json['seeded']
  end

  def test_field_map_is_dropped_once_the_issue_changed_behind_its_back
    fields = 'issue:1:attributes'
    json = sync(key: fields)
    assert_equal 1, json['epoch']
    assert_nil json['saved_text']
    json = sync(key: fields, epoch: 1, since: 0, update: 'QQ==')
    assert_equal 1, json['last_seq']
    doc = RealtimeEditorDocument.find_by(doc_key: fields)
    assert_equal Issue.find(1).lock_version, doc.record_version

    # Same version: the map survives the poll.
    assert_equal ['QQ=='], sync(key: fields, epoch: 1, since: 0)['updates'].pluck('data')

    # A collaborative save moves the record and the map along.
    Issue.find(1).update!(subject: 'Renamed by API')
    doc.record_save!(doc.record_version, Issue.find(1).lock_version)
    assert_equal ['QQ=='], sync(key: fields, epoch: 1, since: 0)['updates'].pluck('data')

    # Any other change to the issue makes the map stale.
    Issue.find(1).update!(subject: 'Renamed again')
    json = sync(key: fields, epoch: 1, since: 1)
    assert_equal 2, json['epoch']
    assert_equal true, json['epoch_changed']
    assert_nil json['reset_by']
    assert_equal [], json['updates']
    assert_equal Issue.find(1).lock_version, doc.reload.record_version
  end

  WIKI = 'wiki:ecookbook:CookBook_documentation'.freeze

  def change_wiki_page_outside_the_draft(text)
    content = WikiPage.find(1).content
    content.text = text
    content.author = User.find(2)
    content.save!
    content.version
  end

  def test_wiki_draft_left_behind_is_dropped_once_the_page_changed_behind_its_back
    sync(key: WIKI)
    sync(key: WIKI, epoch: 1, since: 0, seed: 'QQ==', update: 'Qg==')
    doc = RealtimeEditorDocument.find_by(doc_key: WIKI)
    assert_equal WikiPage.find(1).content.version, doc.record_version
    post :leave, params: { key: WIKI, client_id: 'tab-a' }

    # Saved from a form that did not share this draft (a section edit, the
    # API): the next editor starts from the saved text, not from the draft.
    version = change_wiki_page_outside_the_draft('Saved from a section edit')
    json = sync(key: WIKI, client_id: 'tab-b')
    assert_equal 2, json['epoch']
    assert_equal 'Saved from a section edit', json['saved_text']
    assert_equal [], json['updates']
    assert_equal 0, json['last_seq']
    assert_equal version, doc.reload.record_version
  end

  def test_wiki_draft_somebody_is_still_writing_in_survives_a_change_to_the_page
    sync(key: WIKI)
    sync(key: WIKI, epoch: 1, since: 0, seed: 'QQ==', presence: '1')
    change_wiki_page_outside_the_draft('Saved from a section edit')

    json = sync(key: WIKI, epoch: 1, since: 1, presence: '1')
    assert_equal 1, json['epoch']
    assert_nil json['epoch_changed']

    b = sync(key: WIKI, client_id: 'tab-b')
    assert_equal 1, b['epoch']
    assert_equal ['QQ=='], b['updates'].pluck('data')
  end

  def test_wiki_section_shares_the_page_document_and_returns_range_and_hash
    with_settings text_formatting: 'textile' do
      key = 'wiki:ecookbook:Page_with_sections'
      page = WikiPage.find_by(title: 'Page_with_sections')

      # Full-page editor joins and seeds the page document.
      sync(key: key, client_id: 'full-tab')
      sync(key: key, client_id: 'full-tab', epoch: 1, since: 0, seed: 'U0VFRA==', presence: '1')

      # Section editor joins the exact same document with section=2.
      sec = sync(key: key, client_id: 'sec-tab', section: '2')
      assert_equal 1, sec['epoch']
      assert_equal ['U0VFRA=='], sec['updates'].pluck('data')
      assert_equal ['full-tab'], sec['presences'].pluck('client_id')
      assert_equal 2, sec['section_range'].length
      expected_hash = Redmine::WikiFormatting.formatter.new(page.content.text).get_section(2).last
      assert_equal expected_hash, sec['section_hash']

      # Subsequent idle poll without a collaborative save omits section_range and section_hash.
      poll = sync(key: key, client_id: 'sec-tab', epoch: 1, since: 1, section: '2')
      assert_nil poll['section_range']
      assert_nil poll['section_hash']

      # After a collaborative save, section_hash is returned so peers can submit without conflict.
      doc = RealtimeEditorDocument.find_by(doc_key: key)
      from = page.content.version
      formatter = Redmine::WikiFormatting.formatter.new(page.content.text)
      page.content.text = formatter.update_section(2, "h2. Updated\n\nBody")
      page.content.author = User.find(2)
      page.content.save!
      doc.record_save!(from, page.content.version)

      after = sync(key: key, client_id: 'sec-tab', epoch: 1, since: 1, section: '2')
      assert_equal page.content.version, after['synced_version']
      assert_equal Redmine::WikiFormatting.formatter.new(page.content.text).get_section(2).last, after['section_hash']
    end
  end

  def test_wiki_draft_survives_the_collaborative_save_of_the_page
    sync(key: WIKI)
    sync(key: WIKI, epoch: 1, since: 0, seed: 'QQ==')
    doc = RealtimeEditorDocument.find_by(doc_key: WIKI)
    post :leave, params: { key: WIKI, client_id: 'tab-a' }

    from = doc.record_version
    to = change_wiki_page_outside_the_draft('Saved from the shared form')
    doc.record_save!(from, to)

    json = sync(key: WIKI, client_id: 'tab-b')
    assert_equal 1, json['epoch']
    assert_equal ['QQ=='], json['updates'].pluck('data')
    assert_equal to, json['synced_version']
  end

  def test_description_draft_left_behind_is_dropped_once_the_issue_changed_behind_its_back
    sync
    sync(epoch: 1, since: 0, seed: 'QQ==')
    post :leave, params: { key: KEY, client_id: 'tab-a' }

    Issue.find(1).update!(description: 'Changed through the API')
    json = sync(client_id: 'tab-b')
    assert_equal 2, json['epoch']
    assert_equal 'Changed through the API', json['saved_text']
    assert_equal [], json['updates']
  end

  def test_compaction
    Setting.plugin_redmine_realtime_editor = { 'compact_after' => '10' }
    sync
    12.times { |i| sync(epoch: 1, since: i, update: 'QQ==') }
    json = sync(epoch: 1, since: 12)
    assert_equal true, json['compact_suggested']

    json = sync(epoch: 1, since: 12, snapshot: 'U05BUA==', snapshot_upto: 12)
    assert_equal true, json['compacted']
    assert_nil json['compact_suggested']
    late = sync(client_id: 'tab-c')
    assert_equal ['U05BUA=='], late['updates'].pluck('data')
    assert_equal 12, late['last_seq']
  end

  def test_stale_draft_is_reset_when_nobody_is_around
    sync
    sync(epoch: 1, since: 0, seed: 'QQ==')
    doc = RealtimeEditorDocument.find_by(doc_key: KEY)
    doc.presences.delete_all
    doc.update_columns(updated_at: 2.hours.ago)

    json = sync(client_id: 'tab-b')
    assert_equal 2, json['epoch']
    assert_equal [], json['updates']
  end

  def test_payload_too_large
    sync
    post :sync, params: { key: KEY, client_id: 'tab-a', epoch: 1, since: 0,
                          update: 'A' * (RedmineRealtimeEditor::Settings::MAX_UPDATE_BYTES + 1) }
    assert_response 413
  end

  def test_leave_removes_presence
    sync
    assert_equal 1, RealtimeEditorPresence.count
    post :leave, params: { key: KEY, client_id: 'tab-a' }
    assert_response :no_content
    assert_equal 0, RealtimeEditorPresence.count
  end

  def test_long_poll_returns_when_nothing_arrives
    Setting.plugin_redmine_realtime_editor = { 'long_poll_seconds' => '1' }
    sync
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    json = sync(epoch: 1, since: 0, wait: '1')
    elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
    assert_equal [], json['updates']
    assert_operator elapsed, :>=, 0.9
    assert_operator elapsed, :<, 3
  end

  def test_long_poll_is_disabled_by_default
    sync
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    sync(epoch: 1, since: 0, wait: '1')
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 0.5
  end
end
