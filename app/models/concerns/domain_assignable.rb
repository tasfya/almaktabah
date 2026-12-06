module DomainAssignable
  extend ActiveSupport::Concern

  included do
    has_many :domain_assignments, as: :assignable, dependent: :destroy
    has_many :domains, through: :domain_assignments
    scope :for_domain_id, ->(domain_id) {
      joins(:domain_assignments).where(domain_assignments: { domain_id: domain_id })
    }
    after_save :ensure_default_domain_assignment
  end

  def ensure_default_domain_assignment
    # Assign to the scholar's default domain and own site (programs have no scholar)
    owner = respond_to?(:scholar) ? scholar : nil
    [ owner&.default_domain, owner&.site_domain ].compact.uniq.each do |domain|
      assign_to(domain) unless assigned_to?(domain)
    end

    # Also assign to global default domain
    default_domain = Domain.default
    if default_domain && !assigned_to?(default_domain)
      assign_to(default_domain)
    end
  end

  # Whether a published record's page answers on that site; mirrors the
  # show actions' for_domain_id lookups.
  def served_on?(domain)
    assigned_to?(domain)
  end

  def assigned_to?(domain)
    domain_assignments.exists?(domain: domain)
  end

  def assign_to(domain)
    assignment = domain_assignments.find_or_initialize_by(domain: domain)
    assignment.save!
  end

  def unassign_from(domain)
    domain_assignments.where(domain: domain).destroy_all
  end

  def assigned_domains
    domains
  end
end
