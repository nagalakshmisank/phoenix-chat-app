defmodule PRZMAWeb.Graphql.Types.SocialTypes do
  @moduledoc "Contacts, follows and notifications."
  use Absinthe.Schema.Notation

  alias PRZMAWeb.Graphql.Resolvers.SocialResolver

  object :contact do
    field :contact_did, :string
    field :nickname, :string
    field :display_name, :string
    @desc "direct = added by DID, follow = added from my followers, circle = approved into my circle"
    field :source, :string
    @desc "First label (kept for older app versions)"
    field :contact_type, :string
    @desc "All labels, e.g. [favourite, business]"
    field :labels, list_of(:string)
    field :status, :string
    field :added_at, :integer
  end

  @desc "Result of importContacts."
  object :contact_import_result do
    field :added, :integer
    @desc "Already in my contacts (not changed)"
    field :already, :integer
    @desc "Names in the file that are not PRZMA users"
    field :not_found, list_of(:string)
  end

  object :contact_type do
    field :name, :string
    field :description, :string
    field :is_system, :boolean
  end

  @desc "A user as other users can see them (shared directory)."
  object :account do
    field :did, :string do
      resolve fn account, _args, _res -> {:ok, account["account_did"]} end
    end

    field :nickname, :string
    field :display_name, :string
    field :avatar_cid, :string
  end

  @desc "One PRZMA user in search results, with my follow state for them."
  object :user_card do
    field :did, :string
    field :nickname, :string
    field :display_name, :string
    field :avatar_cid, :string
    field :is_me, :boolean
    @desc "none | requested | following  (from my side)"
    field :follow_status, :string
    @desc "true = this user follows me (accepted)"
    field :follows_me, :boolean
  end

  object :follower do
    field :follower_did, :string
    @desc "Name to show for follower_did (display name, else nickname)"
    field :follower_name, :string do
      resolve fn parent, _, _ -> PRZMAWeb.Graphql.Names.name(parent, :follower_did) end
    end
    field :follower_nickname, :string do
      resolve fn parent, _, _ -> PRZMAWeb.Graphql.Names.nickname(parent, :follower_did) end
    end
    @desc "requested | active | denied | cancelled | removed"
    field :follow_status, :string
    field :dismissed, :boolean
    field :followed_at, :integer
  end

  object :following do
    field :target_did, :string
    @desc "Name to show for target_did (display name, else nickname)"
    field :target_name, :string do
      resolve fn parent, _, _ -> PRZMAWeb.Graphql.Names.name(parent, :target_did) end
    end
    field :nickname, :string
    field :follow_status, :string
    field :followed_at, :integer
  end

  @desc "true = alert me, false = deliver silently. Items are stored and counted either way."
  object :notification_settings do
    field :message, :boolean
    field :circle_message, :boolean
    field :file, :boolean
    field :circle, :boolean
    field :follow, :boolean
  end

  input_object :notification_settings_input do
    field :message, :boolean
    field :circle_message, :boolean
    field :file, :boolean
    field :circle, :boolean
    field :follow, :boolean
  end

  object :social_queries do
    @desc "My contacts. label (or the older contactType) shows only contacts with that label."
    field :contacts, list_of(:contact) do
      arg :contact_type, :string
      arg :label, :string
      resolve &SocialResolver.contacts/2
    end

    @desc "My contacts as a vCard (.vcf) text, optionally one label only."
    field :export_contacts, :string do
      arg :label, :string
      resolve &SocialResolver.export_contacts/2
    end

    field :contact, :contact do
      arg :did, non_null(:string)
      resolve &SocialResolver.contact/2
    end

    @desc "Built-in labels (favourite, friend, family, business, colleague, related_person, ai_contact) plus my own."
    field :contact_types, list_of(:contact_type) do
      resolve &SocialResolver.contact_types/2
    end

    @desc "Find a user by nickname (Keycloak username)."
    field :lookup_user, :account do
      arg :nickname, non_null(:string)
      resolve &SocialResolver.lookup_user/2
    end

    @desc "Find people: active PRZMA users by username (empty query = everyone), max 50 per page; after = last nickname of the previous page."
    field :search_users, list_of(:user_card) do
      arg :query, :string
      arg :limit, :integer
      arg :after, :string
      resolve &SocialResolver.search_users/2
    end

    @desc "People who follow me (accepted requests only)."
    field :followers, list_of(:follower) do
      resolve &SocialResolver.followers/2
    end

    @desc "Follow requests waiting for MY answer (accept / deny)."
    field :follow_requests, list_of(:follower) do
      resolve &SocialResolver.follow_requests/2
    end

    @desc "Follow requests I have sent that are still waiting."
    field :sent_follow_requests, list_of(:following) do
      resolve &SocialResolver.sent_follow_requests/2
    end

    @desc "People I follow."
    field :following, list_of(:following) do
      resolve &SocialResolver.following/2
    end

    @desc "Followers I have not added as contacts (and not dismissed)."
    field :contact_suggestions, list_of(:follower) do
      resolve &SocialResolver.suggestions/2
    end

    @desc "Non-message notifications (follows, circle events), newest first. Message alerts are the unread counts in `threads`."
    field :notifications, list_of(:activity) do
      arg :category, :string
      arg :unread_only, :boolean
      arg :before, :string
      arg :limit, :integer
      resolve &SocialResolver.notifications/2
    end

    field :notification_settings, :notification_settings do
      resolve &SocialResolver.notification_settings/2
    end
  end

  object :social_mutations do
    @desc "Way 1: add a contact directly by DID."
    field :add_contact, :contact do
      arg :did, non_null(:string)
      arg :contact_type, :string
      resolve &SocialResolver.add_contact/2
    end

    @desc "Add a contact by nickname (PRZMA username, with or without @)."
    field :add_contact_by_nickname, :contact do
      arg :nickname, non_null(:string)
      arg :labels, list_of(non_null(:string))
      resolve &SocialResolver.add_contact_by_nickname/2
    end

    @desc "Replace all labels of one contact (max 10)."
    field :set_contact_labels, :contact do
      arg :did, non_null(:string)
      arg :labels, non_null(list_of(non_null(:string)))
      resolve &SocialResolver.set_contact_labels/2
    end

    @desc "Import a vCard (.vcf) text: phone contacts or a business address book. Cards are matched to PRZMA users by DID, nickname or email; label is added to each."
    field :import_contacts, :contact_import_result do
      arg :vcard, non_null(:string)
      arg :label, :string
      resolve &SocialResolver.import_contacts/2
    end

    @desc "Way 2: add one of my followers as a contact."
    field :add_contact_from_follower, :contact do
      arg :did, non_null(:string)
      resolve &SocialResolver.add_contact_from_follower/2
    end

    field :remove_contact, :contact do
      arg :did, non_null(:string)
      resolve &SocialResolver.remove_contact/2
    end

    field :classify_contact, :contact do
      arg :did, non_null(:string)
      arg :contact_type, non_null(:string)
      resolve &SocialResolver.classify_contact/2
    end

    field :create_contact_type, :contact_type do
      arg :name, non_null(:string)
      arg :description, :string
      resolve &SocialResolver.create_contact_type/2
    end

    @desc "Send a follow request. It becomes active only when that user accepts it (followStatus = requested)."
    field :follow_user, :following do
      arg :did, non_null(:string)
      resolve &SocialResolver.follow_user/2
    end

    @desc "Withdraw my pending follow request."
    field :cancel_follow_request, :following do
      arg :did, non_null(:string)
      resolve &SocialResolver.cancel_follow_request/2
    end

    @desc "Accept a follow request: that user becomes my follower."
    field :approve_follow_request, :follower do
      arg :did, non_null(:string)
      resolve &SocialResolver.approve_follow_request/2
    end

    @desc "Refuse a follow request (the requester is not notified)."
    field :deny_follow_request, :follower do
      arg :did, non_null(:string)
      resolve &SocialResolver.deny_follow_request/2
    end

    @desc "Remove one of my followers."
    field :remove_follower, :follower do
      arg :did, non_null(:string)
      resolve &SocialResolver.remove_follower/2
    end

    field :unfollow_user, :following do
      arg :did, non_null(:string)
      resolve &SocialResolver.unfollow_user/2
    end

    @desc "Hide a follower from contactSuggestions."
    field :dismiss_suggestion, :follower do
      arg :did, non_null(:string)
      resolve &SocialResolver.dismiss_suggestion/2
    end

    @desc "Mark all notifications read. Returns the remaining total unread count."
    field :mark_notifications_read, :integer do
      resolve &SocialResolver.mark_notifications_read/2
    end

    field :update_notification_settings, :notification_settings do
      arg :input, non_null(:notification_settings_input)
      resolve &SocialResolver.update_notification_settings/2
    end
  end
end
