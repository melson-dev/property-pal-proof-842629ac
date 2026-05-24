export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[]

export type Database = {
  // Allows to automatically instantiate createClient with right options
  // instead of createClient<Database, { PostgrestVersion: 'XX' }>(URL, KEY)
  __InternalSupabase: {
    PostgrestVersion: "14.5"
  }
  public: {
    Tables: {
      app_events: {
        Row: {
          actor_user_id: string | null
          event_type: string
          id: number
          ip_hash: string | null
          metadata: Json
          occurred_at: string
          subject_id: string | null
          subject_type: string | null
          user_agent: string | null
          workspace_id: string | null
        }
        Insert: {
          actor_user_id?: string | null
          event_type: string
          id?: number
          ip_hash?: string | null
          metadata?: Json
          occurred_at?: string
          subject_id?: string | null
          subject_type?: string | null
          user_agent?: string | null
          workspace_id?: string | null
        }
        Update: {
          actor_user_id?: string | null
          event_type?: string
          id?: number
          ip_hash?: string | null
          metadata?: Json
          occurred_at?: string
          subject_id?: string | null
          subject_type?: string | null
          user_agent?: string | null
          workspace_id?: string | null
        }
        Relationships: []
      }
      areas: {
        Row: {
          code: string | null
          created_at: string
          deleted_at: string | null
          deleted_reason: string | null
          id: string
          level: Database["public"]["Enums"]["area_level"]
          name: string
          parent_id: string | null
          slug: string
          updated_at: string
        }
        Insert: {
          code?: string | null
          created_at?: string
          deleted_at?: string | null
          deleted_reason?: string | null
          id?: string
          level: Database["public"]["Enums"]["area_level"]
          name: string
          parent_id?: string | null
          slug: string
          updated_at?: string
        }
        Update: {
          code?: string | null
          created_at?: string
          deleted_at?: string | null
          deleted_reason?: string | null
          id?: string
          level?: Database["public"]["Enums"]["area_level"]
          name?: string
          parent_id?: string | null
          slug?: string
          updated_at?: string
        }
        Relationships: [
          {
            foreignKeyName: "areas_parent_id_fkey"
            columns: ["parent_id"]
            isOneToOne: false
            referencedRelation: "areas"
            referencedColumns: ["id"]
          },
        ]
      }
      contacts: {
        Row: {
          company_name: string | null
          created_at: string
          created_by: string
          deleted_at: string | null
          deleted_by: string | null
          display_name: string
          first_name: string | null
          id: string
          kind: Database["public"]["Enums"]["contact_kind"]
          last_name: string | null
          primary_email: string | null
          primary_phone_e164: string | null
          primary_phone_raw: string | null
          purge_after: string | null
          search_normalized: string | null
          search_tsv: unknown
          updated_at: string
          updated_by: string
          workspace_id: string
        }
        Insert: {
          company_name?: string | null
          created_at?: string
          created_by: string
          deleted_at?: string | null
          deleted_by?: string | null
          display_name: string
          first_name?: string | null
          id?: string
          kind?: Database["public"]["Enums"]["contact_kind"]
          last_name?: string | null
          primary_email?: string | null
          primary_phone_e164?: string | null
          primary_phone_raw?: string | null
          purge_after?: string | null
          search_normalized?: string | null
          search_tsv?: unknown
          updated_at?: string
          updated_by: string
          workspace_id: string
        }
        Update: {
          company_name?: string | null
          created_at?: string
          created_by?: string
          deleted_at?: string | null
          deleted_by?: string | null
          display_name?: string
          first_name?: string | null
          id?: string
          kind?: Database["public"]["Enums"]["contact_kind"]
          last_name?: string | null
          primary_email?: string | null
          primary_phone_e164?: string | null
          primary_phone_raw?: string | null
          purge_after?: string | null
          search_normalized?: string | null
          search_tsv?: unknown
          updated_at?: string
          updated_by?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "contacts_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      customer_request_areas_excluded: {
        Row: {
          area_id: string
          created_at: string
          request_id: string
        }
        Insert: {
          area_id: string
          created_at?: string
          request_id: string
        }
        Update: {
          area_id?: string
          created_at?: string
          request_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "customer_request_areas_excluded_area_id_fkey"
            columns: ["area_id"]
            isOneToOne: false
            referencedRelation: "areas"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "customer_request_areas_excluded_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "customer_requests"
            referencedColumns: ["id"]
          },
        ]
      }
      customer_request_areas_preferred: {
        Row: {
          area_id: string
          created_at: string
          request_id: string
          weight: number
        }
        Insert: {
          area_id: string
          created_at?: string
          request_id: string
          weight?: number
        }
        Update: {
          area_id?: string
          created_at?: string
          request_id?: string
          weight?: number
        }
        Relationships: [
          {
            foreignKeyName: "customer_request_areas_preferred_area_id_fkey"
            columns: ["area_id"]
            isOneToOne: false
            referencedRelation: "areas"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "customer_request_areas_preferred_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "customer_requests"
            referencedColumns: ["id"]
          },
        ]
      }
      customer_request_building_age_prefs: {
        Row: {
          created_at: string
          request_id: string
          term_id: string
        }
        Insert: {
          created_at?: string
          request_id: string
          term_id: string
        }
        Update: {
          created_at?: string
          request_id?: string
          term_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "customer_request_building_age_prefs_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "customer_requests"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "customer_request_building_age_prefs_term_id_fkey"
            columns: ["term_id"]
            isOneToOne: false
            referencedRelation: "vocabulary_terms"
            referencedColumns: ["id"]
          },
        ]
      }
      customer_request_features_excluded: {
        Row: {
          created_at: string
          feature_tag_id: string
          request_id: string
        }
        Insert: {
          created_at?: string
          feature_tag_id: string
          request_id: string
        }
        Update: {
          created_at?: string
          feature_tag_id?: string
          request_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "customer_request_features_excluded_feature_tag_id_fkey"
            columns: ["feature_tag_id"]
            isOneToOne: false
            referencedRelation: "feature_tag"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "customer_request_features_excluded_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "customer_requests"
            referencedColumns: ["id"]
          },
        ]
      }
      customer_request_features_required: {
        Row: {
          created_at: string
          feature_tag_id: string
          request_id: string
        }
        Insert: {
          created_at?: string
          feature_tag_id: string
          request_id: string
        }
        Update: {
          created_at?: string
          feature_tag_id?: string
          request_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "customer_request_features_required_feature_tag_id_fkey"
            columns: ["feature_tag_id"]
            isOneToOne: false
            referencedRelation: "feature_tag"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "customer_request_features_required_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "customer_requests"
            referencedColumns: ["id"]
          },
        ]
      }
      customer_request_floor_prefs: {
        Row: {
          created_at: string
          request_id: string
          term_id: string
        }
        Insert: {
          created_at?: string
          request_id: string
          term_id: string
        }
        Update: {
          created_at?: string
          request_id?: string
          term_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "customer_request_floor_prefs_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "customer_requests"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "customer_request_floor_prefs_term_id_fkey"
            columns: ["term_id"]
            isOneToOne: false
            referencedRelation: "vocabulary_terms"
            referencedColumns: ["id"]
          },
        ]
      }
      customer_request_property_types: {
        Row: {
          created_at: string
          request_id: string
          term_id: string
        }
        Insert: {
          created_at?: string
          request_id: string
          term_id: string
        }
        Update: {
          created_at?: string
          request_id?: string
          term_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "customer_request_property_types_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "customer_requests"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "customer_request_property_types_term_id_fkey"
            columns: ["term_id"]
            isOneToOne: false
            referencedRelation: "vocabulary_terms"
            referencedColumns: ["id"]
          },
        ]
      }
      customer_request_purposes: {
        Row: {
          created_at: string
          request_id: string
          term_id: string
        }
        Insert: {
          created_at?: string
          request_id: string
          term_id: string
        }
        Update: {
          created_at?: string
          request_id?: string
          term_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "customer_request_purposes_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "customer_requests"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "customer_request_purposes_term_id_fkey"
            columns: ["term_id"]
            isOneToOne: false
            referencedRelation: "vocabulary_terms"
            referencedColumns: ["id"]
          },
        ]
      }
      customer_request_room_counts: {
        Row: {
          created_at: string
          request_id: string
          term_id: string
        }
        Insert: {
          created_at?: string
          request_id: string
          term_id: string
        }
        Update: {
          created_at?: string
          request_id?: string
          term_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "customer_request_room_counts_request_id_fkey"
            columns: ["request_id"]
            isOneToOne: false
            referencedRelation: "customer_requests"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "customer_request_room_counts_term_id_fkey"
            columns: ["term_id"]
            isOneToOne: false
            referencedRelation: "vocabulary_terms"
            referencedColumns: ["id"]
          },
        ]
      }
      customer_requests: {
        Row: {
          budget_max: number | null
          budget_min: number | null
          created_at: string
          created_by: string
          currency_code: Database["public"]["Enums"]["currency_code"]
          customer_id: string
          deleted_at: string | null
          deleted_by: string | null
          id: string
          max_gross_sqm: number | null
          min_gross_sqm: number | null
          op_type: Database["public"]["Enums"]["op_type"]
          owner_user_id: string
          purge_after: string | null
          status_term_id: string
          updated_at: string
          updated_by: string
          visibility: Database["public"]["Enums"]["visibility"]
          workspace_id: string
        }
        Insert: {
          budget_max?: number | null
          budget_min?: number | null
          created_at?: string
          created_by: string
          currency_code: Database["public"]["Enums"]["currency_code"]
          customer_id: string
          deleted_at?: string | null
          deleted_by?: string | null
          id?: string
          max_gross_sqm?: number | null
          min_gross_sqm?: number | null
          op_type: Database["public"]["Enums"]["op_type"]
          owner_user_id: string
          purge_after?: string | null
          status_term_id: string
          updated_at?: string
          updated_by: string
          visibility?: Database["public"]["Enums"]["visibility"]
          workspace_id: string
        }
        Update: {
          budget_max?: number | null
          budget_min?: number | null
          created_at?: string
          created_by?: string
          currency_code?: Database["public"]["Enums"]["currency_code"]
          customer_id?: string
          deleted_at?: string | null
          deleted_by?: string | null
          id?: string
          max_gross_sqm?: number | null
          min_gross_sqm?: number | null
          op_type?: Database["public"]["Enums"]["op_type"]
          owner_user_id?: string
          purge_after?: string | null
          status_term_id?: string
          updated_at?: string
          updated_by?: string
          visibility?: Database["public"]["Enums"]["visibility"]
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "customer_requests_customer_fk"
            columns: ["customer_id"]
            isOneToOne: false
            referencedRelation: "customers"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "customer_requests_status_term_fk"
            columns: ["status_term_id"]
            isOneToOne: false
            referencedRelation: "vocabulary_terms"
            referencedColumns: ["id"]
          },
        ]
      }
      customers: {
        Row: {
          account_owner_user_id: string | null
          assigned_to: string | null
          channel: string | null
          contact_id: string
          created_at: string
          created_by: string
          deleted_at: string | null
          deleted_by: string | null
          id: string
          purge_after: string | null
          source: Database["public"]["Enums"]["customer_source"]
          status: Database["public"]["Enums"]["customer_status"]
          updated_at: string
          updated_by: string
          workspace_id: string
        }
        Insert: {
          account_owner_user_id?: string | null
          assigned_to?: string | null
          channel?: string | null
          contact_id: string
          created_at?: string
          created_by: string
          deleted_at?: string | null
          deleted_by?: string | null
          id?: string
          purge_after?: string | null
          source?: Database["public"]["Enums"]["customer_source"]
          status?: Database["public"]["Enums"]["customer_status"]
          updated_at?: string
          updated_by: string
          workspace_id: string
        }
        Update: {
          account_owner_user_id?: string | null
          assigned_to?: string | null
          channel?: string | null
          contact_id?: string
          created_at?: string
          created_by?: string
          deleted_at?: string | null
          deleted_by?: string | null
          id?: string
          purge_after?: string | null
          source?: Database["public"]["Enums"]["customer_source"]
          status?: Database["public"]["Enums"]["customer_status"]
          updated_at?: string
          updated_by?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "customers_contact_id_fkey"
            columns: ["contact_id"]
            isOneToOne: false
            referencedRelation: "contacts"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "customers_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      feature_tag: {
        Row: {
          category: string
          created_at: string
          deprecated_at: string | null
          id: string
          label_key: string
          slug: string
          sort_order: number
          updated_at: string
        }
        Insert: {
          category: string
          created_at?: string
          deprecated_at?: string | null
          id?: string
          label_key: string
          slug: string
          sort_order?: number
          updated_at?: string
        }
        Update: {
          category?: string
          created_at?: string
          deprecated_at?: string | null
          id?: string
          label_key?: string
          slug?: string
          sort_order?: number
          updated_at?: string
        }
        Relationships: []
      }
      platform_admin_audit: {
        Row: {
          action: Database["public"]["Enums"]["platform_admin_audit_action"]
          actor_user_id: string | null
          created_at: string
          id: number
          reason: string
          target_user_id: string | null
        }
        Insert: {
          action: Database["public"]["Enums"]["platform_admin_audit_action"]
          actor_user_id?: string | null
          created_at?: string
          id?: number
          reason: string
          target_user_id?: string | null
        }
        Update: {
          action?: Database["public"]["Enums"]["platform_admin_audit_action"]
          actor_user_id?: string | null
          created_at?: string
          id?: number
          reason?: string
          target_user_id?: string | null
        }
        Relationships: []
      }
      platform_admins: {
        Row: {
          granted_at: string
          granted_by: string | null
          reason: string
          user_id: string
        }
        Insert: {
          granted_at?: string
          granted_by?: string | null
          reason: string
          user_id: string
        }
        Update: {
          granted_at?: string
          granted_by?: string | null
          reason?: string
          user_id?: string
        }
        Relationships: []
      }
      profiles: {
        Row: {
          created_at: string
          display_name: string | null
          id: string
          locale: string
          timezone: string
          updated_at: string
        }
        Insert: {
          created_at?: string
          display_name?: string | null
          id: string
          locale?: string
          timezone?: string
          updated_at?: string
        }
        Update: {
          created_at?: string
          display_name?: string | null
          id?: string
          locale?: string
          timezone?: string
          updated_at?: string
        }
        Relationships: []
      }
      properties: {
        Row: {
          address_text: string | null
          area_id: string | null
          building_age_term_id: string | null
          created_at: string
          created_by: string
          currency_code: Database["public"]["Enums"]["currency_code"]
          deleted_at: string | null
          deleted_by: string | null
          floor: number | null
          floor_label: string | null
          gross_sqm: number | null
          id: string
          net_sqm: number | null
          op_type: Database["public"]["Enums"]["op_type"]
          owner_contact_id: string | null
          owner_user_id: string
          price: number | null
          property_type_term_id: string | null
          purge_after: string | null
          room_count_term_id: string | null
          status_term_id: string
          title: string
          total_floors: number | null
          updated_at: string
          updated_by: string
          visibility: Database["public"]["Enums"]["visibility"]
          workspace_id: string
        }
        Insert: {
          address_text?: string | null
          area_id?: string | null
          building_age_term_id?: string | null
          created_at?: string
          created_by: string
          currency_code?: Database["public"]["Enums"]["currency_code"]
          deleted_at?: string | null
          deleted_by?: string | null
          floor?: number | null
          floor_label?: string | null
          gross_sqm?: number | null
          id?: string
          net_sqm?: number | null
          op_type: Database["public"]["Enums"]["op_type"]
          owner_contact_id?: string | null
          owner_user_id: string
          price?: number | null
          property_type_term_id?: string | null
          purge_after?: string | null
          room_count_term_id?: string | null
          status_term_id: string
          title: string
          total_floors?: number | null
          updated_at?: string
          updated_by: string
          visibility?: Database["public"]["Enums"]["visibility"]
          workspace_id: string
        }
        Update: {
          address_text?: string | null
          area_id?: string | null
          building_age_term_id?: string | null
          created_at?: string
          created_by?: string
          currency_code?: Database["public"]["Enums"]["currency_code"]
          deleted_at?: string | null
          deleted_by?: string | null
          floor?: number | null
          floor_label?: string | null
          gross_sqm?: number | null
          id?: string
          net_sqm?: number | null
          op_type?: Database["public"]["Enums"]["op_type"]
          owner_contact_id?: string | null
          owner_user_id?: string
          price?: number | null
          property_type_term_id?: string | null
          purge_after?: string | null
          room_count_term_id?: string | null
          status_term_id?: string
          title?: string
          total_floors?: number | null
          updated_at?: string
          updated_by?: string
          visibility?: Database["public"]["Enums"]["visibility"]
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "properties_area_fk"
            columns: ["area_id"]
            isOneToOne: false
            referencedRelation: "areas"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "properties_building_age_term_fk"
            columns: ["building_age_term_id"]
            isOneToOne: false
            referencedRelation: "vocabulary_terms"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "properties_owner_contact_fk"
            columns: ["owner_contact_id"]
            isOneToOne: false
            referencedRelation: "contacts"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "properties_property_type_term_fk"
            columns: ["property_type_term_id"]
            isOneToOne: false
            referencedRelation: "vocabulary_terms"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "properties_room_count_term_fk"
            columns: ["room_count_term_id"]
            isOneToOne: false
            referencedRelation: "vocabulary_terms"
            referencedColumns: ["id"]
          },
          {
            foreignKeyName: "properties_status_term_fk"
            columns: ["status_term_id"]
            isOneToOne: false
            referencedRelation: "vocabulary_terms"
            referencedColumns: ["id"]
          },
        ]
      }
      rate_limit_counters: {
        Row: {
          count: number
          key: string
          window_start: string
          workspace_id: string
        }
        Insert: {
          count: number
          key: string
          window_start: string
          workspace_id: string
        }
        Update: {
          count?: number
          key?: string
          window_start?: string
          workspace_id?: string
        }
        Relationships: []
      }
      storage_upload_intents: {
        Row: {
          actor_user_id: string | null
          app_expires_at: string
          created_at: string
          expected_mime: string
          expected_size_bytes: number
          failure_reason: string | null
          id: string
          status: string
          target_kind: string
          target_payload: Json
          temp_bucket_id: string
          temp_object_key: string
          validated_at: string | null
          workspace_id: string
        }
        Insert: {
          actor_user_id?: string | null
          app_expires_at: string
          created_at?: string
          expected_mime: string
          expected_size_bytes: number
          failure_reason?: string | null
          id?: string
          status: string
          target_kind: string
          target_payload?: Json
          temp_bucket_id: string
          temp_object_key: string
          validated_at?: string | null
          workspace_id: string
        }
        Update: {
          actor_user_id?: string | null
          app_expires_at?: string
          created_at?: string
          expected_mime?: string
          expected_size_bytes?: number
          failure_reason?: string | null
          id?: string
          status?: string
          target_kind?: string
          target_payload?: Json
          temp_bucket_id?: string
          temp_object_key?: string
          validated_at?: string | null
          workspace_id?: string
        }
        Relationships: []
      }
      vocabulary_terms: {
        Row: {
          category: string
          created_at: string
          deprecated_at: string | null
          id: string
          label_key: string
          slug: string
          sort_order: number
          updated_at: string
        }
        Insert: {
          category: string
          created_at?: string
          deprecated_at?: string | null
          id?: string
          label_key: string
          slug: string
          sort_order?: number
          updated_at?: string
        }
        Update: {
          category?: string
          created_at?: string
          deprecated_at?: string | null
          id?: string
          label_key?: string
          slug?: string
          sort_order?: number
          updated_at?: string
        }
        Relationships: []
      }
      workspace_members: {
        Row: {
          created_at: string
          role: Database["public"]["Enums"]["workspace_role"]
          user_id: string
          workspace_id: string
        }
        Insert: {
          created_at?: string
          role: Database["public"]["Enums"]["workspace_role"]
          user_id: string
          workspace_id: string
        }
        Update: {
          created_at?: string
          role?: Database["public"]["Enums"]["workspace_role"]
          user_id?: string
          workspace_id?: string
        }
        Relationships: [
          {
            foreignKeyName: "workspace_members_workspace_id_fkey"
            columns: ["workspace_id"]
            isOneToOne: false
            referencedRelation: "workspaces"
            referencedColumns: ["id"]
          },
        ]
      }
      workspaces: {
        Row: {
          created_at: string
          currency: string
          id: string
          is_personal: boolean
          locale: string
          name: string
          owner_user_id: string
          slug: string
          timezone: string
          updated_at: string
        }
        Insert: {
          created_at?: string
          currency?: string
          id?: string
          is_personal?: boolean
          locale?: string
          name: string
          owner_user_id: string
          slug: string
          timezone?: string
          updated_at?: string
        }
        Update: {
          created_at?: string
          currency?: string
          id?: string
          is_personal?: boolean
          locale?: string
          name?: string
          owner_user_id?: string
          slug?: string
          timezone?: string
          updated_at?: string
        }
        Relationships: []
      }
    }
    Views: {
      [_ in never]: never
    }
    Functions: {
      current_user_has_min_workspace_role: {
        Args: {
          _min: Database["public"]["Enums"]["workspace_role"]
          _workspace_id: string
        }
        Returns: boolean
      }
      current_user_has_workspace_role: {
        Args: {
          _role: Database["public"]["Enums"]["workspace_role"]
          _workspace_id: string
        }
        Returns: boolean
      }
      current_user_is_platform_admin: { Args: never; Returns: boolean }
      current_user_is_workspace_member: {
        Args: { _workspace_id: string }
        Returns: boolean
      }
      server_consume_rate_limit: {
        Args: {
          _key: string
          _limit: number
          _window_seconds: number
          _ws: string
        }
        Returns: boolean
      }
      server_gate3_contact_create: {
        Args: { _actor_user_id: string; _payload: Json; _workspace_id: string }
        Returns: Json
      }
      server_gate3_contact_restore: {
        Args: { _actor_user_id: string; _contact_id: string }
        Returns: Json
      }
      server_gate3_contact_trash: {
        Args: {
          _actor_user_id: string
          _contact_id: string
          _reason: Database["public"]["Enums"]["trash_reason"]
        }
        Returns: Json
      }
      server_gate3_contact_update: {
        Args: { _actor_user_id: string; _contact_id: string; _payload: Json }
        Returns: Json
      }
      server_gate3_customer_assign: {
        Args: {
          _actor_user_id: string
          _assigned_to: string
          _customer_id: string
        }
        Returns: Json
      }
      server_gate3_customer_change_status: {
        Args: {
          _actor_user_id: string
          _customer_id: string
          _to_status: Database["public"]["Enums"]["customer_status"]
        }
        Returns: Json
      }
      server_gate3_customer_create: {
        Args: { _actor_user_id: string; _contact_id: string; _payload: Json }
        Returns: Json
      }
      server_gate3_customer_restore: {
        Args: { _actor_user_id: string; _customer_id: string }
        Returns: Json
      }
      server_gate3_customer_trash: {
        Args: {
          _actor_user_id: string
          _customer_id: string
          _reason: Database["public"]["Enums"]["trash_reason"]
        }
        Returns: Json
      }
      server_gate3_customer_update: {
        Args: { _actor_user_id: string; _customer_id: string; _payload: Json }
        Returns: Json
      }
      server_gate4a_request_create: {
        Args: {
          _actor_user_id: string
          _budget_max?: number
          _budget_min?: number
          _currency_code: Database["public"]["Enums"]["currency_code"]
          _customer_id: string
          _max_gross_sqm?: number
          _min_gross_sqm?: number
          _op_type: Database["public"]["Enums"]["op_type"]
          _status_slug?: string
          _visibility?: Database["public"]["Enums"]["visibility"]
        }
        Returns: Json
      }
      server_gate4a_request_default_list: {
        Args: {
          _actor_user_id: string
          _limit?: number
          _offset?: number
          _workspace_id: string
        }
        Returns: Json
      }
      server_gate4a_request_restore: {
        Args: { _actor_user_id: string; _request_id: string }
        Returns: Json
      }
      server_gate4a_request_set_areas: {
        Args: {
          _actor_user_id: string
          _excluded?: Json
          _preferred?: Json
          _request_id: string
        }
        Returns: Json
      }
      server_gate4a_request_set_features: {
        Args: {
          _actor_user_id: string
          _excluded?: Json
          _request_id: string
          _required?: Json
        }
        Returns: Json
      }
      server_gate4a_request_set_status: {
        Args: {
          _actor_user_id: string
          _request_id: string
          _status_slug: string
        }
        Returns: Json
      }
      server_gate4a_request_set_visibility: {
        Args: {
          _actor_user_id: string
          _request_id: string
          _visibility: Database["public"]["Enums"]["visibility"]
        }
        Returns: Json
      }
      server_gate4a_request_set_vocab_building_age_prefs: {
        Args: { _actor_user_id: string; _request_id: string; _term_ids?: Json }
        Returns: Json
      }
      server_gate4a_request_set_vocab_floor_prefs: {
        Args: { _actor_user_id: string; _request_id: string; _term_ids?: Json }
        Returns: Json
      }
      server_gate4a_request_set_vocab_property_types: {
        Args: { _actor_user_id: string; _request_id: string; _term_ids?: Json }
        Returns: Json
      }
      server_gate4a_request_set_vocab_purposes: {
        Args: { _actor_user_id: string; _request_id: string; _term_ids?: Json }
        Returns: Json
      }
      server_gate4a_request_set_vocab_room_counts: {
        Args: { _actor_user_id: string; _request_id: string; _term_ids?: Json }
        Returns: Json
      }
      server_gate4a_request_trash: {
        Args: {
          _actor_user_id: string
          _reason: Database["public"]["Enums"]["trash_reason"]
          _request_id: string
        }
        Returns: Json
      }
      server_gate4a_request_update: {
        Args: {
          _actor_user_id: string
          _budget_max?: number
          _budget_min?: number
          _clear_fields?: string[]
          _currency_code?: Database["public"]["Enums"]["currency_code"]
          _max_gross_sqm?: number
          _min_gross_sqm?: number
          _op_type?: Database["public"]["Enums"]["op_type"]
          _request_id: string
        }
        Returns: Json
      }
      server_gate4b_property_create: {
        Args: {
          _actor_user_id: string
          _address_text?: string
          _area_id?: string
          _building_age_term_id?: string
          _currency_code?: Database["public"]["Enums"]["currency_code"]
          _floor?: number
          _floor_label?: string
          _gross_sqm?: number
          _net_sqm?: number
          _op_type: Database["public"]["Enums"]["op_type"]
          _owner_contact_id?: string
          _price?: number
          _property_type_term_id?: string
          _room_count_term_id?: string
          _status_slug?: string
          _title: string
          _total_floors?: number
          _visibility?: Database["public"]["Enums"]["visibility"]
          _workspace_id: string
        }
        Returns: Json
      }
      server_gate4b_property_default_list: {
        Args: {
          _actor_user_id: string
          _limit?: number
          _offset?: number
          _workspace_id: string
        }
        Returns: Json
      }
      server_gate4b_property_restore: {
        Args: { _actor_user_id: string; _property_id: string }
        Returns: Json
      }
      server_gate4b_property_set_status: {
        Args: {
          _actor_user_id: string
          _property_id: string
          _status_slug: string
        }
        Returns: Json
      }
      server_gate4b_property_set_visibility: {
        Args: {
          _actor_user_id: string
          _property_id: string
          _visibility: Database["public"]["Enums"]["visibility"]
        }
        Returns: Json
      }
      server_gate4b_property_trash: {
        Args: {
          _actor_user_id: string
          _property_id: string
          _reason: Database["public"]["Enums"]["trash_reason"]
        }
        Returns: Json
      }
      server_gate4b_property_update: {
        Args: {
          _actor_user_id: string
          _address_text?: string
          _area_id?: string
          _building_age_term_id?: string
          _clear_fields?: string[]
          _currency_code?: Database["public"]["Enums"]["currency_code"]
          _floor?: number
          _floor_label?: string
          _gross_sqm?: number
          _net_sqm?: number
          _op_type?: Database["public"]["Enums"]["op_type"]
          _owner_contact_id?: string
          _price?: number
          _property_id: string
          _property_type_term_id?: string
          _room_count_term_id?: string
          _title?: string
          _total_floors?: number
        }
        Returns: Json
      }
    }
    Enums: {
      area_level: "country" | "province" | "district"
      contact_kind: "person" | "company"
      currency_code: "TRY" | "USD" | "EUR" | "GBP"
      customer_source:
        | "unknown"
        | "manual"
        | "website_form"
        | "referral"
        | "phone_inbound"
        | "walk_in"
        | "import"
        | "marketplace"
        | "social_media"
        | "partner"
      customer_status:
        | "lead_new"
        | "contacted"
        | "qualified"
        | "proposal"
        | "negotiation"
        | "won"
        | "lost"
        | "inactive"
      op_type: "sale" | "rent"
      platform_admin_audit_action: "granted" | "revoked" | "seeded"
      trash_reason:
        | "user_request"
        | "duplicate"
        | "mistake"
        | "not_relevant"
        | "other"
      visibility: "private" | "workspace"
      workspace_role: "viewer" | "agent" | "admin" | "owner"
    }
    CompositeTypes: {
      [_ in never]: never
    }
  }
}

type DatabaseWithoutInternals = Omit<Database, "__InternalSupabase">

type DefaultSchema = DatabaseWithoutInternals[Extract<keyof Database, "public">]

export type Tables<
  DefaultSchemaTableNameOrOptions extends
    | keyof (DefaultSchema["Tables"] & DefaultSchema["Views"])
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
        DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])
    : never = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? (DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"] &
      DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Views"])[TableName] extends {
      Row: infer R
    }
    ? R
    : never
  : DefaultSchemaTableNameOrOptions extends keyof (DefaultSchema["Tables"] &
        DefaultSchema["Views"])
    ? (DefaultSchema["Tables"] &
        DefaultSchema["Views"])[DefaultSchemaTableNameOrOptions] extends {
        Row: infer R
      }
      ? R
      : never
    : never

export type TablesInsert<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Insert: infer I
    }
    ? I
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Insert: infer I
      }
      ? I
      : never
    : never

export type TablesUpdate<
  DefaultSchemaTableNameOrOptions extends
    | keyof DefaultSchema["Tables"]
    | { schema: keyof DatabaseWithoutInternals },
  TableName extends DefaultSchemaTableNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"]
    : never = never,
> = DefaultSchemaTableNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaTableNameOrOptions["schema"]]["Tables"][TableName] extends {
      Update: infer U
    }
    ? U
    : never
  : DefaultSchemaTableNameOrOptions extends keyof DefaultSchema["Tables"]
    ? DefaultSchema["Tables"][DefaultSchemaTableNameOrOptions] extends {
        Update: infer U
      }
      ? U
      : never
    : never

export type Enums<
  DefaultSchemaEnumNameOrOptions extends
    | keyof DefaultSchema["Enums"]
    | { schema: keyof DatabaseWithoutInternals },
  EnumName extends DefaultSchemaEnumNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"]
    : never = never,
> = DefaultSchemaEnumNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[DefaultSchemaEnumNameOrOptions["schema"]]["Enums"][EnumName]
  : DefaultSchemaEnumNameOrOptions extends keyof DefaultSchema["Enums"]
    ? DefaultSchema["Enums"][DefaultSchemaEnumNameOrOptions]
    : never

export type CompositeTypes<
  PublicCompositeTypeNameOrOptions extends
    | keyof DefaultSchema["CompositeTypes"]
    | { schema: keyof DatabaseWithoutInternals },
  CompositeTypeName extends PublicCompositeTypeNameOrOptions extends {
    schema: keyof DatabaseWithoutInternals
  }
    ? keyof DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"]
    : never = never,
> = PublicCompositeTypeNameOrOptions extends {
  schema: keyof DatabaseWithoutInternals
}
  ? DatabaseWithoutInternals[PublicCompositeTypeNameOrOptions["schema"]]["CompositeTypes"][CompositeTypeName]
  : PublicCompositeTypeNameOrOptions extends keyof DefaultSchema["CompositeTypes"]
    ? DefaultSchema["CompositeTypes"][PublicCompositeTypeNameOrOptions]
    : never

export const Constants = {
  public: {
    Enums: {
      area_level: ["country", "province", "district"],
      contact_kind: ["person", "company"],
      currency_code: ["TRY", "USD", "EUR", "GBP"],
      customer_source: [
        "unknown",
        "manual",
        "website_form",
        "referral",
        "phone_inbound",
        "walk_in",
        "import",
        "marketplace",
        "social_media",
        "partner",
      ],
      customer_status: [
        "lead_new",
        "contacted",
        "qualified",
        "proposal",
        "negotiation",
        "won",
        "lost",
        "inactive",
      ],
      op_type: ["sale", "rent"],
      platform_admin_audit_action: ["granted", "revoked", "seeded"],
      trash_reason: [
        "user_request",
        "duplicate",
        "mistake",
        "not_relevant",
        "other",
      ],
      visibility: ["private", "workspace"],
      workspace_role: ["viewer", "agent", "admin", "owner"],
    },
  },
} as const
